-- Private order tracking, separate payment and order status, stock counts, moderated reviews,
-- and the figures behind the Daily sales and Customers pages. Keeps all existing data.

-- Orders ------------------------------------------------------------------------
-- customer_key: a random value kept by the customer's own browser. It links that browser's orders
--   together, so a phone number alone never opens anyone's order history.
-- payment_alert: something staff must check, such as money arriving for an order that was already closed.
alter table public.orders
  add column customer_key uuid,
  add column paid_at timestamptz,
  add column paid_via text check (paid_via in ('razorpay','manual')),
  add column payment_alert text,
  drop constraint orders_payment_status_check,
  add constraint orders_payment_status_check check (payment_status in ('pending','paid','failed','expired','refunded'));
create index orders_customer_key_idx on public.orders(customer_key) where customer_key is not null;

-- Finishing an order no longer marks it paid.
drop trigger trg_sync_completed_order_payment_status on public.orders;
drop function public.sync_completed_order_payment_status();

alter table public.orders add constraint orders_paid_not_cancelled
  check (payment_status <> 'paid' or status not in ('cancelled','not_converted'));

-- Stock counts ------------------------------------------------------------------
-- quantity is optional. Empty means "not counted": only the In-stock / Out of stock switch applies, as before.
-- With a number, orders take from it and closed orders give it back once. order_items.stock_held is what was taken.
alter table public.branch_product_stock add column quantity integer check (quantity >= 0);
alter table public.order_items add column stock_held integer not null default 0 check (stock_held >= 0);

create function public.hold_order_stock(p_order_id uuid, p_partial boolean) returns boolean
language plpgsql security definer set search_path = '' as $$
declare
  v_item record;
  v_left integer;
  v_take integer;
  v_full boolean := true;
begin
  for v_item in
    select i.id, i.product_id, i.quantity, i.product_name_snapshot, o.branch_id
    from public.order_items i join public.orders o on o.id = i.order_id
    where i.order_id = p_order_id and i.stock_held = 0 and i.product_id is not null and o.branch_id is not null
    order by i.product_id, i.id
  loop
    select quantity into v_left from public.branch_product_stock
      where product_id = v_item.product_id and branch_id = v_item.branch_id for update;
    continue when v_left is null;
    v_take := least(v_left, v_item.quantity);
    if v_take < v_item.quantity then
      if not p_partial then
        raise exception '%', case when v_left = 0 then format('%s is out of stock at this location. Please check other location to order.', v_item.product_name_snapshot)
          else format('Only %s left of %s at this location. Please reduce the quantity.', v_left, v_item.product_name_snapshot) end;
      end if;
      v_full := false;
    end if;
    update public.branch_product_stock set quantity = quantity - v_take, updated_at = now()
      where product_id = v_item.product_id and branch_id = v_item.branch_id;
    update public.order_items set stock_held = v_take where id = v_item.id;
  end loop;
  return v_full;
end $$;

create function public.release_order_stock(p_order_id uuid) returns void
language plpgsql security definer set search_path = '' as $$
declare v_item record;
begin
  for v_item in
    select i.id, i.product_id, i.stock_held, o.branch_id
    from public.order_items i join public.orders o on o.id = i.order_id
    where i.order_id = p_order_id and i.stock_held > 0 order by i.product_id, i.id for update of i
  loop
    update public.branch_product_stock set quantity = quantity + v_item.stock_held, updated_at = now()
      where product_id = v_item.product_id and branch_id = v_item.branch_id and quantity is not null;
    update public.order_items set stock_held = 0 where id = v_item.id;
  end loop;
end $$;
revoke all on function public.hold_order_stock(uuid, boolean) from public, anon, authenticated;
revoke all on function public.release_order_stock(uuid) from public, anon, authenticated;

-- Order rules -------------------------------------------------------------------
create function public.check_order_status() returns trigger
language plpgsql set search_path = '' as $$
begin
  if new.status is distinct from old.status then
    if new.order_type = 'TAKEAWAY' and new.status = 'out_for_delivery' then
      raise exception 'Takeaway orders cannot be out for delivery.';
    end if;
    if new.order_type = 'ONLINE DELIVERY' and new.status = 'ready_for_pickup' then
      raise exception 'Delivery orders cannot be ready for pickup.';
    end if;
    if new.payment_status = 'paid' and new.status in ('cancelled','not_converted') then
      raise exception 'This order is paid. Return the money first, then choose Record refund.';
    end if;
    if new.payment_status = 'refunded' and new.status not in ('cancelled','completed') then
      raise exception 'This order was refunded, so it cannot be reopened.';
    end if;
  end if;
  return new;
end $$;

-- Runs whoever or whatever changed the status, so history and stock are always right.
create function public.after_order_status() returns trigger
language plpgsql security definer set search_path = '' as $$
declare
  was_closed boolean := old.status in ('cancelled','not_converted');
  is_closed boolean := new.status in ('cancelled','not_converted');
  v_late boolean := coalesce(current_setting('spidy.late_payment', true), '') = 'yes';
begin
  insert into public.order_status_history(order_id, old_status, new_status, changed_by) values (new.id, old.status, new.status, auth.uid());
  if is_closed and not was_closed then perform public.release_order_stock(new.id);
  elsif was_closed and not is_closed then
    if not public.hold_order_stock(new.id, v_late) then
      update public.orders set payment_alert = concat_ws(' ', payment_alert, 'There was not enough counted stock left for this order.') where id = new.id;
    end if;
  end if;
  return null;
end $$;
revoke all on function public.check_order_status() from public, anon, authenticated;
revoke all on function public.after_order_status() from public, anon, authenticated;
create trigger trg_check_order_status before update on public.orders for each row execute function public.check_order_status();
create trigger trg_after_order_status after update of status on public.orders for each row
  when (old.status is distinct from new.status) execute function public.after_order_status();

-- The dashboard may change progress and delivery date directly. Payment changes only through the functions below.
revoke update on public.orders from authenticated;
grant update (status, delivery_date, updated_at) on public.orders to authenticated;

-- Payments ----------------------------------------------------------------------
-- Called by the server functions only after Razorpay has confirmed a captured payment. Safe to repeat.
create function public.record_online_payment(p_razorpay_order_id text, p_razorpay_payment_id text, p_amount_paise bigint) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare v public.orders%rowtype; v_closed boolean;
begin
  select * into v from public.orders where razorpay_order_id = p_razorpay_order_id for update;
  if not found then return jsonb_build_object('result', 'not_found'); end if;
  if round(v.total * 100) <> p_amount_paise then return jsonb_build_object('result', 'mismatch'); end if;
  if v.payment_status in ('paid','refunded') then
    if v.razorpay_payment_id = p_razorpay_payment_id then return jsonb_build_object('result', 'duplicate', 'order', public.customer_order_json(v)); end if;
    update public.orders set payment_alert = 'A second payment arrived for this order (' || p_razorpay_payment_id || '). Check Razorpay and refund it if needed.',
      razorpay_payment_id = coalesce(razorpay_payment_id, p_razorpay_payment_id), updated_at = now() where id = v.id;
    return jsonb_build_object('result', 'already_paid', 'order', public.customer_order_json(v));
  end if;
  v_closed := v.status in ('cancelled','not_converted');
  perform set_config('spidy.late_payment', 'yes', true);
  update public.orders set payment_status = 'paid', paid_via = 'razorpay', paid_at = now(), payment_method = 'online',
    razorpay_payment_id = p_razorpay_payment_id, updated_at = now(),
    -- A declined attempt followed by a successful one is normal. Money for an expired or cancelled order is not.
    payment_alert = case when v_closed and v.payment_status <> 'failed'
      then 'Payment arrived after this order was closed, so it was reopened. Prepare it, or refund the customer.' end,
    status = case when v_closed or v.status in ('pending','whatsapp_initiated') then 'confirmed' else v.status end
    where id = v.id;
  perform set_config('spidy.late_payment', '', true);
  select * into v from public.orders where id = v.id;
  return jsonb_build_object('result', 'paid', 'order', public.customer_order_json(v));
end $$;

-- An online payment that was declined ('failed') or never finished ('expired'). Never touches a paid order.
create function public.record_unpaid_online_order(p_order_id uuid, p_result text) returns text
language plpgsql security definer set search_path = '' as $$
declare v public.orders%rowtype;
begin
  if p_result is null or p_result not in ('failed','expired') then raise exception 'Invalid payment result'; end if;
  select * into v from public.orders where id = p_order_id and payment_method = 'online' for update;
  if not found then return 'not_found'; end if;
  if v.payment_status <> 'pending' then return v.payment_status; end if;
  update public.orders set payment_status = p_result, status = case when v.status = 'pending' then 'cancelled' else v.status end, updated_at = now() where id = v.id;
  return p_result;
end $$;
revoke all on function public.record_online_payment(text, text, bigint) from public, anon, authenticated;
revoke all on function public.record_unpaid_online_order(uuid, text) from public, anon, authenticated;
grant execute on function public.record_online_payment(text, text, bigint) to service_role;
grant execute on function public.record_unpaid_online_order(uuid, text) to service_role;

-- p_action: 'paid' = money received by hand, 'undo_paid' = marked by mistake, 'refunded' = money already returned.
create function public.admin_set_payment(p_order_id uuid, p_action text) returns void
language plpgsql security definer set search_path = '' as $$
declare v public.orders%rowtype;
begin
  if not public.is_spidy_admin() then raise exception 'Administrator access required'; end if;
  select * into v from public.orders where id = p_order_id for update;
  if not found then raise exception 'Order not found'; end if;
  if p_action = 'paid' then
    if v.payment_status in ('paid','refunded') then raise exception 'This order is already %.', v.payment_status; end if;
    if v.status in ('cancelled','not_converted') then raise exception 'This order is closed. Reopen it first, then mark it as paid.'; end if;
    update public.orders set payment_status = 'paid', paid_via = 'manual', paid_at = now(), updated_at = now() where id = v.id;
  elsif p_action = 'undo_paid' then
    if v.payment_status <> 'paid' or v.paid_via is distinct from 'manual' or v.razorpay_payment_id is not null then raise exception 'Only a payment marked by hand can be undone.'; end if;
    update public.orders set payment_status = 'pending', paid_via = null, paid_at = null, updated_at = now() where id = v.id;
  elsif p_action = 'refunded' then
    if v.payment_status <> 'paid' then raise exception 'Only a paid order can be refunded.'; end if;
    update public.orders set payment_status = 'refunded', payment_alert = null,
      status = case when v.status = 'completed' then v.status else 'cancelled' end, updated_at = now() where id = v.id;
  else raise exception 'Unknown payment action'; end if;
  insert into public.audit_events(actor_id, action, details) values (auth.uid(), 'payment_' || p_action,
    jsonb_build_object('order_reference', v.order_reference, 'from', v.payment_status, 'total', v.total));
end $$;
revoke all on function public.admin_set_payment(uuid, text) from public, anon;
grant execute on function public.admin_set_payment(uuid, text) to authenticated;

-- Reviews -----------------------------------------------------------------------
alter table public.customer_reviews
  add column order_id uuid references public.orders(id) on delete set null,
  add column order_reference text,
  add column order_date timestamptz,
  add column status text not null default 'pending' check (status in ('pending','approved','rejected')),
  add column edited_at timestamptz,
  add column status_changed_at timestamptz;
create unique index customer_reviews_one_per_order on public.customer_reviews(order_id);

drop policy "Anyone can submit a review" on public.customer_reviews;
drop policy "Public can read reviews" on public.customer_reviews;
create policy "Public can read approved reviews" on public.customer_reviews for select to anon, authenticated using (status = 'approved');
create policy "Admins read all reviews" on public.customer_reviews for select to authenticated using ((select public.is_spidy_admin()));
create policy "Admins update reviews" on public.customer_reviews for update to authenticated
  using ((select public.is_spidy_admin())) with check ((select public.is_spidy_admin()));
revoke all on public.customer_reviews from anon, authenticated;
-- Visitors never see which order a review belongs to.
grant select (id, customer_name, rating, description, image_url, created_at, status) on public.customer_reviews to anon, authenticated;
grant update (customer_name, rating, description, status, edited_at, status_changed_at), delete on public.customer_reviews to authenticated;
-- Photos are uploaded with a one-time link from the order service, only for a completed order.
drop policy "Public can upload review images" on storage.objects;

create function public.submit_order_review(p_order_reference text, p_customer_phone text, p_name text, p_rating integer, p_description text, p_image_url text default null) returns text
language plpgsql security definer set search_path = '' as $$
declare v public.orders%rowtype;
begin
  select * into v from public.orders o where o.order_reference = upper(trim(p_order_reference))
    and length(regexp_replace(p_customer_phone, '\D', '', 'g')) >= 8
    and right(regexp_replace(o.customer_phone, '\D', '', 'g'), 10) = right(regexp_replace(p_customer_phone, '\D', '', 'g'), 10);
  if not found then raise exception 'We could not match that order and phone number.'; end if;
  if v.status <> 'completed' then raise exception 'You can review this order once it is completed.'; end if;
  if p_image_url is not null and position('/customer-review-images/' || v.id::text || '-' in p_image_url) = 0 then raise exception 'That photo does not belong to this order.'; end if;
  insert into public.customer_reviews(order_id, order_reference, order_date, customer_name, rating, description, image_url)
    values (v.id, v.order_reference, v.created_at, trim(p_name), p_rating, trim(p_description), p_image_url);
  return 'pending';
exception when unique_violation then raise exception 'You have already reviewed this order.';
end $$;
revoke all on function public.submit_order_review(text, text, text, integer, text, text) from public;
grant execute on function public.submit_order_review(text, text, text, integer, text, text) to anon, authenticated;

create function public.admin_list_reviews() returns jsonb
language plpgsql stable security definer set search_path = '' as $$
begin
  if not public.is_spidy_admin() then raise exception 'Administrator access required'; end if;
  return (select coalesce(jsonb_agg(to_jsonb(r) || jsonb_build_object('order_customer_name', o.customer_name, 'order_customer_phone', o.customer_phone,
      'order_branch', o.branch_name_snapshot) order by r.created_at desc), '[]'::jsonb)
    from public.customer_reviews r left join public.orders o on o.id = r.order_id);
end $$;
revoke all on function public.admin_list_reviews() from public, anon;
grant execute on function public.admin_list_reviews() to authenticated;

-- Tracking ----------------------------------------------------------------------
do $do$
declare
  d text := pg_get_functiondef('public.customer_order_json(public.orders)'::regprocedure);
  anchor text := $q$'created_at', o.created_at,$q$;
begin
  if position(anchor in d) = 0 then raise exception 'Expected order fields not found'; end if;
  execute replace(d, anchor, anchor || $q$ 'is_bulk', o.is_bulk, 'delivery_date', o.delivery_date,
    'review_status', (select r.status from public.customer_reviews r where r.order_id = o.id),$q$);
end $do$;

-- Every order the customer has proved is theirs: orders whose reference and phone number both match,
-- plus orders with that phone number placed from the same browser as one of those.
create function public.get_customer_orders(p_order_references text[], p_customer_phone text) returns jsonb
language sql stable security definer set search_path = '' as $$
  with phone as (
    select * from public.orders o
    where length(regexp_replace(p_customer_phone, '\D', '', 'g')) >= 8
      and right(regexp_replace(o.customer_phone, '\D', '', 'g'), 10) = right(regexp_replace(p_customer_phone, '\D', '', 'g'), 10)
  ), proved as (
    select id, customer_key from phone where order_reference = any (select upper(trim(r)) from unnest(p_order_references[1:50]) r)
  )
  select coalesce(jsonb_agg(public.customer_order_json(o) order by o.created_at desc), '[]'::jsonb)
  from public.orders o where o.id in (
    select id from proved union select p.id from phone p join proved k on p.customer_key = k.customer_key)
$$;
revoke all on function public.get_customer_orders(text[], text) from public;
grant execute on function public.get_customer_orders(text[], text) to anon, authenticated;
-- Older copies of the site still call this one. It now follows the same rule.
create or replace function public.get_customer_order_history(p_order_reference text, p_customer_phone text) returns jsonb
language sql stable security definer set search_path = '' as $$ select public.get_customer_orders(array[p_order_reference], p_customer_phone) $$;

do $do$
declare
  d text := pg_get_functiondef('public.create_customer_order(text,text,text,text,uuid,text,jsonb,numeric,numeric,text,jsonb)'::regprocedure);
  pair text[];
begin
  foreach pair slice 1 in array array[
    [$q$p_delivery_location jsonb DEFAULT NULL::jsonb)$q$, $q$p_delivery_location jsonb DEFAULT NULL::jsonb, p_customer_key uuid DEFAULT NULL::uuid)$q$],
    [$q$delivery_location_source, is_bulk)$q$, $q$delivery_location_source, is_bulk, customer_key)$q$],
    [$q$v_place->>'source', v_bulk)$q$, $q$v_place->>'source', v_bulk, p_customer_key)$q$],
    [$q$  insert into public.order_status_history(order_id, old_status, new_status)$q$,
     $q$  perform public.hold_order_stock(v_order.id, false);
  insert into public.order_status_history(order_id, old_status, new_status)$q$]
  ] loop
    if position(pair[1] in d) = 0 then raise exception 'Expected text not found: %', pair[1]; end if;
    d := replace(d, pair[1], pair[2]);
  end loop;
  execute d;
end $do$;
drop function public.create_customer_order(text,text,text,text,uuid,text,jsonb,numeric,numeric,text,jsonb);
revoke all on function public.create_customer_order(text,text,text,text,uuid,text,jsonb,numeric,numeric,text,jsonb,uuid) from public, anon, authenticated;
grant execute on function public.create_customer_order(text,text,text,text,uuid,text,jsonb,numeric,numeric,text,jsonb,uuid) to service_role;

-- Owner reports -----------------------------------------------------------------
-- One India calendar day, from every saved order. Days follow when the order was placed.
create function public.admin_daily_sales(p_date date, p_branch_id uuid default null) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
begin
  if not public.is_spidy_admin() then raise exception 'Administrator access required'; end if;
  if p_date is null then raise exception 'Please choose a date'; end if;
  return (
    with day as (
      select o.*, o.status in ('cancelled','not_converted') as closed, coalesce(o.branch_name_snapshot, 'Not recorded') as branch
      from public.orders o
      where o.created_at >= (p_date::timestamp at time zone 'Asia/Kolkata') and o.created_at < ((p_date + 1)::timestamp at time zone 'Asia/Kolkata')
        and (p_branch_id is null or o.branch_id = p_branch_id)
    ), figures as (
      select grouping(branch) as is_total, branch,
        count(*) as orders,
        count(*) filter (where not closed) as active_orders,
        coalesce(sum(total) filter (where not closed and payment_status <> 'refunded'), 0) as revenue,
        coalesce(sum(total) filter (where payment_status = 'paid'), 0) as paid,
        count(*) filter (where payment_status = 'paid') as paid_orders,
        coalesce(sum(total) filter (where payment_status = 'paid' and paid_via = 'razorpay'), 0) as paid_razorpay,
        coalesce(sum(total) filter (where payment_status = 'paid' and paid_via is distinct from 'razorpay'), 0) as paid_by_hand,
        coalesce(sum(total) filter (where not closed and payment_status not in ('paid','refunded')), 0) as unpaid,
        count(*) filter (where not closed and payment_status not in ('paid','refunded')) as unpaid_orders,
        count(*) filter (where closed) as cancelled_orders,
        coalesce(sum(total) filter (where closed), 0) as cancelled_value,
        count(*) filter (where closed and payment_status in ('failed','expired')) as unfinished_payments,
        count(*) filter (where payment_status = 'refunded') as refunded_orders,
        coalesce(sum(total) filter (where payment_status = 'refunded'), 0) as refunded,
        count(*) filter (where status = 'completed') as completed_orders,
        count(*) filter (where order_type = 'TAKEAWAY' and not closed) as takeaway_orders,
        count(*) filter (where order_type = 'ONLINE DELIVERY' and not closed) as delivery_orders,
        count(*) filter (where is_bulk and not closed) as bulk_orders
      from day group by rollup (branch)
    )
    select jsonb_build_object('date', p_date,
      'total', (select to_jsonb(f) - 'is_total' - 'branch' from figures f where is_total = 1),
      'branches', (select coalesce(jsonb_agg(to_jsonb(f) - 'is_total' order by branch), '[]'::jsonb) from figures f where is_total = 0)));
end $$;

-- One row per phone number. Spending counts only money received and not refunded.
create function public.admin_customers() returns jsonb
language plpgsql stable security definer set search_path = '' as $$
begin
  if not public.is_spidy_admin() then raise exception 'Administrator access required'; end if;
  return (select coalesce(jsonb_agg(to_jsonb(c) order by c.last_order desc), '[]'::jsonb) from (
    select right(regexp_replace(customer_phone, '\D', '', 'g'), 10) as key,
      (array_agg(customer_name order by created_at desc))[1] as name,
      (array_agg(customer_phone order by created_at desc))[1] as phone,
      count(*) as orders,
      count(*) filter (where status in ('cancelled','not_converted')) as cancelled_orders,
      coalesce(sum(total) filter (where payment_status = 'paid'), 0) as spent,
      coalesce(sum(total) filter (where payment_status not in ('paid','refunded') and status not in ('cancelled','not_converted')), 0) as unpaid,
      max(created_at) as last_order
    from public.orders group by 1) c);
end $$;

create function public.admin_customer_orders(p_key text) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
begin
  if not public.is_spidy_admin() then raise exception 'Administrator access required'; end if;
  return (select coalesce(jsonb_agg(public.customer_order_json(o) order by o.created_at desc), '[]'::jsonb)
    from public.orders o where right(regexp_replace(o.customer_phone, '\D', '', 'g'), 10) = p_key);
end $$;
revoke all on function public.admin_daily_sales(date, uuid) from public, anon;
revoke all on function public.admin_customers() from public, anon;
revoke all on function public.admin_customer_orders(text) from public, anon;
grant execute on function public.admin_daily_sales(date, uuid) to authenticated;
grant execute on function public.admin_customers() to authenticated;
grant execute on function public.admin_customer_orders(text) to authenticated;
