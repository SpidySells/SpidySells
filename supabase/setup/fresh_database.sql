-- Spidy Sells: complete database setup for a brand-new Supabase project.
-- Replaces the 13 incremental migrations, which cannot be replayed from scratch.

-- Tables -------------------------------------------------------------------
create table public.admin_users (
  user_id uuid primary key references auth.users(id) on delete cascade,
  created_at timestamptz not null default now()
);
create table public.branches (
  id uuid primary key default gen_random_uuid(),
  name text not null,
  address text,
  google_maps_url text,
  contact_phone text,
  active boolean not null default false,
  takeaway_enabled boolean not null default true,
  delivery_enabled boolean not null default false,
  opening_hours text not null default 'Open 4:00 PM – 7:30 PM · Closed Tuesdays & Fridays',
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create table public.products (
  id uuid primary key default gen_random_uuid(),
  name text not null,
  description text not null default '',
  price numeric(10,2) not null check (price >= 0),
  image_url text,
  published boolean not null default false,
  available boolean not null default false,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create table public.business_settings (
  id uuid primary key default gen_random_uuid(),
  business_name text not null default 'Spidy Sells',
  whatsapp_number text not null default '918910882074',
  currency text not null default 'INR',
  delivery_enabled boolean not null default false,
  delivery_charge numeric(10,2) not null default 0 check (delivery_charge >= 0),
  pickup_instructions text,
  updated_at timestamptz not null default now()
);
create table public.orders (
  id uuid primary key default gen_random_uuid(),
  order_reference text not null unique default ('SS-' || upper(substr(encode(extensions.gen_random_bytes(6), 'hex'), 1, 10))),
  order_type text not null check (order_type in ('TAKEAWAY','ONLINE DELIVERY')),
  customer_name text not null,
  customer_phone text not null,
  delivery_address text,
  branch_id uuid references public.branches(id) on delete set null,
  branch_name_snapshot text,
  notes text,
  subtotal numeric(10,2) not null check (subtotal >= 0),
  delivery_charge numeric(10,2) not null default 0 check (delivery_charge >= 0),
  delivery_distance_km numeric(10,3) check (delivery_distance_km >= 0),
  total numeric(10,2) not null check (total >= 0),
  status text not null default 'pending' check (status in ('pending','whatsapp_initiated','confirmed','preparing','ready_for_pickup','out_for_delivery','completed','cancelled','not_converted')),
  payment_method text not null constraint orders_payment_method_check check (payment_method in ('cash_on_pickup','online')),
  payment_status text not null default 'pending' constraint orders_payment_status_check check (payment_status in ('pending','paid','failed','refunded')),
  razorpay_order_id text,
  razorpay_payment_id text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  check (order_type <> 'ONLINE DELIVERY' or delivery_address is not null)
);
create index orders_created_at_idx on public.orders(created_at desc);
create index orders_status_idx on public.orders(status);
create index orders_branch_idx on public.orders(branch_id);
create index orders_phone_idx on public.orders (right(regexp_replace(customer_phone, '\D', '', 'g'), 10));
create unique index orders_razorpay_order_id_unique on public.orders(razorpay_order_id) where razorpay_order_id is not null;
create unique index orders_razorpay_payment_id_unique on public.orders(razorpay_payment_id) where razorpay_payment_id is not null;

create table public.order_items (
  id uuid primary key default gen_random_uuid(),
  order_id uuid not null references public.orders(id) on delete cascade,
  product_id uuid references public.products(id) on delete set null,
  product_name_snapshot text not null,
  quantity integer not null check (quantity > 0),
  unit_price numeric(10,2) not null check (unit_price >= 0),
  line_total numeric(10,2) not null check (line_total >= 0)
);
create index order_items_order_idx on public.order_items(order_id);
create index order_items_product_idx on public.order_items(product_id);

create table public.order_status_history (
  id uuid primary key default gen_random_uuid(),
  order_id uuid not null references public.orders(id) on delete cascade,
  old_status text,
  new_status text not null,
  changed_by uuid references auth.users(id) on delete set null,
  changed_at timestamptz not null default now()
);
create index order_status_history_order_idx on public.order_status_history(order_id);
create index order_status_history_actor_idx on public.order_status_history(changed_by);

create table public.audit_events (
  id uuid primary key default gen_random_uuid(),
  actor_id uuid references auth.users(id) on delete set null,
  action text not null,
  details jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default now()
);
create index audit_events_actor_idx on public.audit_events(actor_id);

create table public.branch_product_stock (
  product_id uuid not null references public.products(id) on delete cascade,
  branch_id uuid not null references public.branches(id) on delete cascade,
  status text not null default 'in_stock' check (status in ('in_stock','out_of_stock')),
  updated_at timestamptz not null default now(),
  primary key (product_id, branch_id)
);
create index branch_product_stock_branch_idx on public.branch_product_stock(branch_id);

create table public.customer_reviews (
  id uuid primary key default gen_random_uuid(),
  customer_name text not null check (char_length(trim(customer_name)) between 1 and 100),
  rating integer not null check (rating between 1 and 5),
  description text not null check (char_length(trim(description)) between 1 and 4000),
  image_url text check (image_url ~ '^https://[a-z0-9]+\.supabase\.co/storage/v1/object/public/customer-review-images/[A-Za-z0-9._-]+$'),
  created_at timestamptz not null default now()
);
create index customer_reviews_created_idx on public.customer_reviews(created_at desc);

-- Row level security -------------------------------------------------------
alter table public.admin_users enable row level security;
alter table public.branches enable row level security;
alter table public.products enable row level security;
alter table public.business_settings enable row level security;
alter table public.orders enable row level security;
alter table public.order_items enable row level security;
alter table public.order_status_history enable row level security;
alter table public.audit_events enable row level security;
alter table public.branch_product_stock enable row level security;
alter table public.customer_reviews enable row level security;

create function public.is_spidy_admin() returns boolean
language sql stable security definer set search_path = '' as $$
  select exists (select 1 from public.admin_users where user_id = auth.uid())
$$;
revoke all on function public.is_spidy_admin() from public, anon;
grant execute on function public.is_spidy_admin() to authenticated;

-- Visitors get only what the storefront needs; admins are limited by the policies below.
revoke all on all tables in schema public from anon, authenticated;
grant select on public.branches, public.products, public.business_settings, public.branch_product_stock, public.customer_reviews to anon, authenticated;
grant insert (customer_name, rating, description, image_url) on public.customer_reviews to anon, authenticated;
grant insert, update, delete on public.branches, public.products, public.business_settings, public.branch_product_stock to authenticated;
grant delete on public.customer_reviews to authenticated;
grant select on public.admin_users, public.order_items to authenticated;
grant select, update on public.orders to authenticated;
grant select, insert on public.order_status_history, public.audit_events to authenticated;

create policy "Admins read admin roster" on public.admin_users for select to authenticated using ((select public.is_spidy_admin()));
create policy "Public reads active branches" on public.branches for select to anon, authenticated using (active);
create policy "Admins manage branches" on public.branches for all to authenticated using ((select public.is_spidy_admin())) with check ((select public.is_spidy_admin()));
create policy "Public reads published available products" on public.products for select to anon, authenticated using (published and available);
create policy "Admins manage products" on public.products for all to authenticated using ((select public.is_spidy_admin())) with check ((select public.is_spidy_admin()));
create policy "Public reads business settings" on public.business_settings for select to anon, authenticated using (true);
create policy "Admins manage business settings" on public.business_settings for all to authenticated using ((select public.is_spidy_admin())) with check ((select public.is_spidy_admin()));
create policy "Admins read orders" on public.orders for select to authenticated using ((select public.is_spidy_admin()));
create policy "Admins update orders" on public.orders for update to authenticated using ((select public.is_spidy_admin())) with check ((select public.is_spidy_admin()));
create policy "Admins read order items" on public.order_items for select to authenticated using ((select public.is_spidy_admin()));
create policy "Admins read status history" on public.order_status_history for select to authenticated using ((select public.is_spidy_admin()));
create policy "Admins add status history" on public.order_status_history for insert to authenticated with check ((select public.is_spidy_admin()) and changed_by = (select auth.uid()));
create policy "Admins read audit events" on public.audit_events for select to authenticated using ((select public.is_spidy_admin()));
create policy "Admins insert audit events" on public.audit_events for insert to authenticated with check ((select public.is_spidy_admin()) and actor_id = (select auth.uid()));
create policy "Public reads stock for visible products" on public.branch_product_stock for select to anon, authenticated using (
  exists (select 1 from public.branches b where b.id = branch_id and b.active)
  and exists (select 1 from public.products p where p.id = product_id and p.published and p.available)
);
create policy "Admins manage branch product stock" on public.branch_product_stock for all to authenticated using ((select public.is_spidy_admin())) with check ((select public.is_spidy_admin()));
create policy "Public can read reviews" on public.customer_reviews for select to anon, authenticated using (true);
create policy "Anyone can submit a review" on public.customer_reviews for insert to anon, authenticated with check (char_length(trim(customer_name)) between 1 and 100);
create policy "Admins can delete reviews" on public.customer_reviews for delete to authenticated using ((select public.is_spidy_admin()));

-- Triggers -----------------------------------------------------------------
create function public.seed_branch_product_stock_for_product() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  insert into public.branch_product_stock(product_id, branch_id)
  select new.id, b.id from public.branches b on conflict do nothing;
  return new;
end $$;
create function public.seed_branch_product_stock_for_branch() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  insert into public.branch_product_stock(product_id, branch_id)
  select p.id, new.id from public.products p on conflict do nothing;
  return new;
end $$;
create function public.sync_completed_order_payment_status() returns trigger
language plpgsql set search_path = '' as $$
begin
  if new.status = 'completed' then new.payment_status := 'paid'; end if;
  return new;
end $$;
revoke all on function public.seed_branch_product_stock_for_product() from public, anon, authenticated;
revoke all on function public.seed_branch_product_stock_for_branch() from public, anon, authenticated;
revoke all on function public.sync_completed_order_payment_status() from public, anon, authenticated;
create trigger seed_branch_stock_after_product_insert after insert on public.products for each row execute function public.seed_branch_product_stock_for_product();
create trigger seed_product_stock_after_branch_insert after insert on public.branches for each row execute function public.seed_branch_product_stock_for_branch();
create trigger trg_sync_completed_order_payment_status before insert or update on public.orders for each row execute function public.sync_completed_order_payment_status();

-- Ordering -----------------------------------------------------------------
-- Only the spidy-order-api Edge Function (service role) may call this.
create function public.create_customer_order(
  p_order_type text, p_customer_name text, p_customer_phone text, p_delivery_address text,
  p_branch_id uuid, p_notes text, p_items jsonb, p_delivery_distance_km numeric,
  p_delivery_charge numeric default 0, p_payment_method text default 'online'
) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  v_order public.orders%rowtype;
  v_branch public.branches%rowtype;
  v_product public.products%rowtype;
  v_item jsonb;
  v_lines jsonb := '[]'::jsonb;
  v_qty integer;
  v_price numeric(10,2);
  v_name text;
  v_size text;
  v_subtotal numeric(10,2) := 0;
  v_delivery numeric(10,2) := 0;
begin
  if p_order_type is null or p_order_type not in ('TAKEAWAY','ONLINE DELIVERY') then raise exception 'Invalid order type'; end if;
  if length(trim(coalesce(p_customer_name,''))) < 1 or length(trim(coalesce(p_customer_phone,''))) < 8 then raise exception 'Name and valid phone are required'; end if;
  if p_order_type = 'ONLINE DELIVERY' and length(trim(coalesce(p_delivery_address,''))) < 5 then raise exception 'Delivery address is required'; end if;
  if p_items is null or jsonb_typeof(p_items) <> 'array' or jsonb_array_length(p_items) = 0 then raise exception 'Cart is empty'; end if;
  if p_payment_method is null or p_payment_method not in ('cash_on_pickup','online') then raise exception 'Invalid payment method. Cash on delivery is not available.'; end if;
  if p_order_type = 'ONLINE DELIVERY' and p_payment_method <> 'online' then raise exception 'Online delivery requires online payment. Cash on delivery is not available.'; end if;

  if p_branch_id is null then raise exception 'Please select your store location'; end if;
  select * into v_branch from public.branches where id = p_branch_id and active;
  if not found then raise exception 'Selected store location is unavailable'; end if;
  if p_order_type = 'TAKEAWAY' and not v_branch.takeaway_enabled then raise exception 'Takeaway is not available at this location'; end if;

  if p_order_type = 'ONLINE DELIVERY' then
    if not v_branch.delivery_enabled then raise exception 'Delivery is not available at this location'; end if;
    if not exists (select 1 from public.business_settings where delivery_enabled) then raise exception 'Online delivery is not configured'; end if;
    if p_delivery_distance_km is null or p_delivery_distance_km < 0 then raise exception 'A valid driving distance is required'; end if;
    v_delivery := ceil(p_delivery_distance_km * 15);
    if coalesce(p_delivery_charge, -1) <> v_delivery then raise exception 'Delivery charge does not match the driving distance'; end if;
  end if;

  for v_item in select * from jsonb_array_elements(p_items) loop
    v_qty := (v_item->>'quantity')::integer;
    if v_qty is null or v_qty < 1 or v_qty > 50 then raise exception 'Invalid quantity'; end if;
    select * into v_product from public.products where id = (v_item->>'product_id')::uuid and published and available;
    if not found then raise exception 'A product is no longer available'; end if;
    if not exists (select 1 from public.branch_product_stock s where s.product_id = v_product.id and s.branch_id = p_branch_id and s.status = 'in_stock') then
      raise exception 'Product "%" is out of stock at this location. Please check other location to order.', v_product.name;
    end if;
    v_name := v_product.name;
    v_price := v_product.price;
    -- Classic Tiramisu sizes. These prices must match the ones in src/App.jsx.
    if v_product.id = '11111111-1111-4111-8111-111111111111'::uuid then
      v_size := coalesce(v_item->>'variant_ml', '300');
      if v_size not in ('200','300') then raise exception 'Please select a valid Classic Tiramisu size'; end if;
      v_price := case v_size when '200' then 99.00 else 130.00 end;
      v_name := v_product.name || ' (' || v_size || ' ml)';
    elsif v_item ? 'variant_ml' then
      raise exception 'Invalid product variant';
    end if;
    v_subtotal := v_subtotal + v_price * v_qty;
    v_lines := v_lines || jsonb_build_object('product_id', v_product.id, 'name', v_name, 'qty', v_qty, 'price', v_price);
  end loop;

  insert into public.orders(order_type, customer_name, customer_phone, delivery_address, branch_id, branch_name_snapshot, notes,
    subtotal, delivery_charge, delivery_distance_km, total, status, payment_method, payment_status)
  values (p_order_type, trim(p_customer_name), trim(p_customer_phone),
    case when p_order_type = 'ONLINE DELIVERY' then trim(p_delivery_address) end,
    p_branch_id, v_branch.name, nullif(trim(coalesce(p_notes,'')), ''),
    v_subtotal, v_delivery, case when p_order_type = 'ONLINE DELIVERY' then p_delivery_distance_km end, v_subtotal + v_delivery,
    case when p_payment_method = 'online' then 'pending' else 'confirmed' end, p_payment_method, 'pending')
  returning * into v_order;

  insert into public.order_items(order_id, product_id, product_name_snapshot, quantity, unit_price, line_total)
  select v_order.id, (l->>'product_id')::uuid, l->>'name', (l->>'qty')::integer, (l->>'price')::numeric, (l->>'price')::numeric * (l->>'qty')::integer
  from jsonb_array_elements(v_lines) l;
  insert into public.order_status_history(order_id, old_status, new_status) values (v_order.id, null, v_order.status);

  return public.customer_order_json(v_order);
end $$;

-- The shape the storefront reads for confirmations, tracking and history.
create function public.customer_order_json(o public.orders) returns jsonb
language sql stable set search_path = '' as $$
  select jsonb_build_object(
    'id', o.id, 'order_reference', o.order_reference, 'order_type', o.order_type,
    'customer_name', o.customer_name, 'customer_phone', o.customer_phone, 'delivery_address', o.delivery_address,
    'branch_id', o.branch_id, 'branch_name', o.branch_name_snapshot,
    'branch_address', (select b.address from public.branches b where b.id = o.branch_id),
    'notes', o.notes, 'subtotal', o.subtotal, 'delivery_charge', o.delivery_charge,
    'delivery_distance_km', o.delivery_distance_km, 'total', o.total, 'status', o.status,
    'payment_method', o.payment_method, 'payment_status', o.payment_status, 'created_at', o.created_at,
    'items', (select coalesce(jsonb_agg(jsonb_build_object('product_name_snapshot', i.product_name_snapshot, 'quantity', i.quantity,
        'unit_price', i.unit_price, 'line_total', i.line_total) order by i.product_name_snapshot, i.id), '[]'::jsonb)
      from public.order_items i where i.order_id = o.id))
$$;

-- Customer lookups need both the order reference and the checkout phone number.
create function public.get_customer_order_status(p_order_reference text, p_customer_phone text) returns jsonb
language sql stable security definer set search_path = '' as $$
  select public.customer_order_json(o) from public.orders o
  where o.order_reference = upper(trim(p_order_reference))
    and length(regexp_replace(p_customer_phone, '\D', '', 'g')) >= 8
    and right(regexp_replace(o.customer_phone, '\D', '', 'g'), 10) = right(regexp_replace(p_customer_phone, '\D', '', 'g'), 10)
$$;
create function public.get_customer_order_history(p_order_reference text, p_customer_phone text) returns jsonb
language sql stable security definer set search_path = '' as $$
  select coalesce(jsonb_agg(public.customer_order_json(o) order by o.created_at desc), '[]'::jsonb)
  from (
    select * from public.orders x
    where public.get_customer_order_status(p_order_reference, p_customer_phone) is not null
      and right(regexp_replace(x.customer_phone, '\D', '', 'g'), 10) = right(regexp_replace(p_customer_phone, '\D', '', 'g'), 10)
    order by x.created_at desc limit 100
  ) o
$$;

create function public.admin_reset_orders(p_confirmation text) returns integer
language plpgsql security definer set search_path = '' as $$
declare v_count integer;
begin
  if not public.is_spidy_admin() then raise exception 'Administrator access required'; end if;
  if p_confirmation is distinct from 'RESET ALL ORDERS' then raise exception 'Confirmation text did not match'; end if;
  select count(*) into v_count from public.orders;
  insert into public.audit_events(actor_id, action, details) values (auth.uid(), 'reset_orders', jsonb_build_object('deleted_order_count', v_count));
  delete from public.orders where true;
  return v_count;
end $$;

revoke all on function public.create_customer_order(text,text,text,text,uuid,text,jsonb,numeric,numeric,text) from public, anon, authenticated;
grant execute on function public.create_customer_order(text,text,text,text,uuid,text,jsonb,numeric,numeric,text) to service_role;
revoke all on function public.customer_order_json(public.orders) from public, anon, authenticated;
revoke all on function public.get_customer_order_status(text,text) from public;
grant execute on function public.get_customer_order_status(text,text) to anon, authenticated;
revoke all on function public.get_customer_order_history(text,text) from public;
grant execute on function public.get_customer_order_history(text,text) to anon, authenticated;
revoke all on function public.admin_reset_orders(text) from public, anon;
grant execute on function public.admin_reset_orders(text) to authenticated;

-- Review photos ------------------------------------------------------------
insert into storage.buckets(id, name, public, file_size_limit, allowed_mime_types)
values ('customer-review-images','customer-review-images', true, 5242880, array['image/jpeg','image/png','image/webp']);
create policy "Public can upload review images" on storage.objects for insert to anon, authenticated with check (bucket_id = 'customer-review-images');
create policy "Admins can list review images" on storage.objects for select to authenticated using (bucket_id = 'customer-review-images' and (select public.is_spidy_admin()));
create policy "Admins can delete review images" on storage.objects for delete to authenticated using (bucket_id = 'customer-review-images' and (select public.is_spidy_admin()));

-- Starting data, taken from the existing site --------------------------------
insert into public.business_settings(business_name) values ('Spidy Sells');
insert into public.branches(name, address, active, takeaway_enabled, delivery_enabled, opening_hours) values
 ('Kolkata', 'Spidy Sales, Don Bosco Circle, MBWA, Beniapukur, Kolkata, West Bengal 700017', true, true, false, 'Open 4:00 PM – 7:30 PM · Closed Tuesdays & Fridays'),
 ('Howrah', 'Bankra Kabar Para, Life Line Pharmacy, Howrah, West Bengal', true, true, false, '8:30 AM–12 PM · 8:30 PM–11 PM · Closed Tuesdays & Fridays');
insert into public.products(id, name, description, price, image_url, published, available) values
 ('11111111-1111-4111-8111-111111111111', 'Classic Tiramisu', 'Coffee-kissed layers, soft cream, and a delicate dusting of cocoa. A little moment of joy.', 130,
  'https://images.unsplash.com/photo-1571877227200-a0d98ea607e9?auto=format&fit=crop&w=1200&q=85', true, true);

-- Later additions ------------------------------------------------------------
-- Editable price for the 200 ml Classic Tiramisu. The 300 ml size uses products.price.
alter table public.products add column if not exists price_200ml numeric(10,2) check (price_200ml >= 0);
update public.products set price_200ml = 99 where id = '11111111-1111-4111-8111-111111111111' and price_200ml is null;

do $do$
declare
  d text := pg_get_functiondef('public.create_customer_order(text,text,text,text,uuid,text,jsonb,numeric,numeric,text)'::regprocedure);
  old_line text := $q$v_price := case v_size when '200' then 99.00 else 130.00 end;$q$;
  old_note text := '-- Classic Tiramisu sizes. These prices must match the ones in src/App.jsx.';
begin
  if position(old_line in d) = 0 then raise exception 'Expected tiramisu price line not found'; end if;
  d := replace(d, old_line, $q$v_price := case v_size when '200' then coalesce(v_product.price_200ml, 99.00) else v_product.price end;$q$);
  d := replace(d, old_note, '-- Classic Tiramisu sizes: 300 ml uses price, 200 ml uses price_200ml.');
  execute d;
end $do$;

-- Payment messages can arrive late, twice or out of order. Once an order is paid,
-- the server functions can no longer move it back, cancel it or mark it unpaid.
-- Staff changes made in the dashboard are not affected.
create function public.protect_paid_orders() returns trigger
language plpgsql set search_path = '' as $$
begin
  if current_user = 'service_role' and old.payment_status in ('paid','refunded') then
    new.status := old.status;
    new.payment_status := old.payment_status;
    new.payment_method := old.payment_method;
    new.razorpay_payment_id := coalesce(old.razorpay_payment_id, new.razorpay_payment_id);
  end if;
  return new;
end $$;
revoke all on function public.protect_paid_orders() from public, anon, authenticated;
create trigger trg_protect_paid_orders before update on public.orders for each row execute function public.protect_paid_orders();

-- Daily export: every order placed on one calendar day, India Standard Time. Owner accounts only.
create function public.admin_export_orders(p_date date) returns jsonb
language plpgsql stable security invoker set search_path = '' as $$
declare v_result jsonb;
begin
  if not public.is_spidy_admin() then raise exception 'Administrator access required'; end if;
  if p_date is null then raise exception 'Please choose a date'; end if;
  select coalesce(jsonb_agg(jsonb_build_object(
    'order_reference', o.order_reference,
    'placed_at_ist', to_char(o.created_at at time zone 'Asia/Kolkata', 'YYYY-MM-DD HH24:MI:SS'),
    'customer_name', o.customer_name, 'customer_phone', o.customer_phone,
    'delivery_address', o.delivery_address, 'branch', o.branch_name_snapshot,
    'order_type', o.order_type, 'delivery_distance_km', o.delivery_distance_km,
    'subtotal', o.subtotal, 'delivery_charge', o.delivery_charge, 'total', o.total,
    'payment_method', o.payment_method, 'payment_status', o.payment_status,
    'razorpay_payment_id', o.razorpay_payment_id, 'status', o.status, 'notes', o.notes,
    'items', (select coalesce(jsonb_agg(jsonb_build_object('name', i.product_name_snapshot, 'quantity', i.quantity,
        'unit_price', i.unit_price, 'line_total', i.line_total) order by i.product_name_snapshot, i.id), '[]'::jsonb)
      from public.order_items i where i.order_id = o.id)
  ) order by o.created_at, o.id), '[]'::jsonb) into v_result
  from public.orders o
  where o.created_at >= (p_date::timestamp at time zone 'Asia/Kolkata')
    and o.created_at < ((p_date + 1)::timestamp at time zone 'Asia/Kolkata');
  return v_result;
end $$;
revoke all on function public.admin_export_orders(date) from public, anon;
grant execute on function public.admin_export_orders(date) to authenticated;

-- Opening hours enforcement ---------------------------------------------------
-- Opening hours the order system can check. India time.
-- closed_days: 0 = Sunday ... 6 = Saturday. slots: [["opens","closes"], ...] in 24-hour time.
-- A branch without a schedule is treated as open.
alter table public.branches add column if not exists weekly_hours jsonb
  check (weekly_hours is null or (jsonb_typeof(weekly_hours->'slots') = 'array' and jsonb_typeof(weekly_hours->'closed_days') = 'array'));

update public.branches set weekly_hours = '{"closed_days":[2,5],"slots":[["16:00","19:30"]]}'
  where weekly_hours is null and opening_hours = 'Open 4:00 PM – 7:30 PM · Closed Tuesdays & Fridays';
update public.branches set weekly_hours = '{"closed_days":[2,5],"slots":[["08:30","12:00"],["20:30","23:00"]]}'
  where weekly_hours is null and opening_hours = '8:30 AM–12 PM · 8:30 PM–11 PM · Closed Tuesdays & Fridays';

create function public.branch_hours_status(p_hours jsonb, p_at timestamptz) returns jsonb
language plpgsql stable set search_path = '' as $$
declare
  v_local timestamp := p_at at time zone 'Asia/Kolkata';
  v_day date;
  v_slot record;
begin
  if p_hours is null then return jsonb_build_object('open', true); end if;
  for i in 0..7 loop
    v_day := v_local::date + i;
    continue when p_hours->'closed_days' @> to_jsonb(extract(dow from v_day)::integer);
    for v_slot in
      select v_day + (s->>0)::time as opens, v_day + (s->>1)::time as closes
      from jsonb_array_elements(p_hours->'slots') s order by (s->>0)::time
    loop
      if v_local >= v_slot.opens and v_local < v_slot.closes then return jsonb_build_object('open', true); end if;
      if v_slot.opens > v_local then
        return jsonb_build_object('open', false, 'next', to_char(v_slot.opens, 'FMDay, FMDD FMMonth "at" FMHH12:MI AM'));
      end if;
    end loop;
  end loop;
  return jsonb_build_object('open', false, 'next', null);
end $$;
revoke all on function public.branch_hours_status(jsonb, timestamptz) from public, anon, authenticated;

do $do$
declare
  d text := pg_get_functiondef('public.create_customer_order(text,text,text,text,uuid,text,jsonb,numeric,numeric,text)'::regprocedure);
  anchor text := $q$  if p_order_type = 'TAKEAWAY' and not v_branch.takeaway_enabled then$q$;
begin
  if position(anchor in d) = 0 then raise exception 'Expected branch check not found'; end if;
  d := replace(d, '  v_delivery numeric(10,2) := 0;', '  v_delivery numeric(10,2) := 0;' || chr(10) || '  v_hours jsonb;');
  d := replace(d, anchor, $q$  v_hours := public.branch_hours_status(v_branch.weekly_hours, now());
  if not (v_hours->>'open')::boolean then
    raise exception '% is closed right now. %', v_branch.name,
      coalesce('It opens on ' || (v_hours->>'next') || '.', 'Please choose another branch.');
  end if;
$q$ || anchor);
  if position('v_hours jsonb' in d) = 0 then raise exception 'Hours variable was not added'; end if;
  execute d;
end $do$;

-- Delivery location -----------------------------------------------------------
-- The exact delivery point and address details for delivery orders. There is no distance limit.
-- Only owner accounts can read these: customer lookups go through customer_order_json, which leaves the coordinates out.
-- delivery_location_source: gps = device location, pin = placed on the map, address = looked up from the typed address (approximate).
alter table public.orders
  add column delivery_house text,
  add column delivery_area text,
  add column delivery_landmark text,
  add column delivery_pincode text check (delivery_pincode ~ '^[1-9][0-9]{5}$'),
  add column delivery_latitude numeric(9,6) check (delivery_latitude between -90 and 90),
  add column delivery_longitude numeric(9,6) check (delivery_longitude between -180 and 180),
  add column delivery_location_source text check (delivery_location_source in ('gps','pin','address')),
  add constraint orders_delivery_point_complete check (
    (delivery_latitude is null) = (delivery_longitude is null) and (delivery_latitude is null) = (delivery_location_source is null));

do $do$
declare
  d text := pg_get_functiondef('public.create_customer_order(text,text,text,text,uuid,text,jsonb,numeric,numeric,text)'::regprocedure);
  pair text[];
begin
  foreach pair slice 1 in array array[
    [$q$p_payment_method text DEFAULT 'online'::text)$q$, $q$p_payment_method text DEFAULT 'online'::text, p_delivery_location jsonb DEFAULT NULL::jsonb)$q$],
    [$q$    v_delivery := ceil(p_delivery_distance_km * 15);$q$,
     $q$    if p_delivery_location->>'latitude' is null or p_delivery_location->>'longitude' is null
      or length(trim(coalesce(p_delivery_location->>'house',''))) < 1 or p_delivery_location->>'pincode' is null then
      raise exception 'Please add your house number, PIN code and delivery location';
    end if;
    v_delivery := ceil(p_delivery_distance_km * 15);$q$],
    [$q$delivery_charge, delivery_distance_km, total, status, payment_method, payment_status)$q$,
     $q$delivery_charge, delivery_distance_km, total, status, payment_method, payment_status,
    delivery_house, delivery_area, delivery_landmark, delivery_pincode, delivery_latitude, delivery_longitude, delivery_location_source)$q$],
    [$q$p_payment_method, 'pending')$q$,
     $q$p_payment_method, 'pending',
    nullif(trim(v_place->>'house'), ''), nullif(trim(v_place->>'area'), ''), nullif(trim(v_place->>'landmark'), ''), v_place->>'pincode',
    (v_place->>'latitude')::numeric, (v_place->>'longitude')::numeric, v_place->>'source')$q$],
    [$q$  v_hours jsonb;$q$,
     $q$  v_hours jsonb;
  v_place jsonb := case when p_order_type = 'ONLINE DELIVERY' then p_delivery_location end;$q$]
  ] loop
    if position(pair[1] in d) = 0 then raise exception 'Expected text not found: %', pair[1]; end if;
    d := replace(d, pair[1], pair[2]);
  end loop;
  execute d;
end $do$;
drop function public.create_customer_order(text,text,text,text,uuid,text,jsonb,numeric,numeric,text);
revoke all on function public.create_customer_order(text,text,text,text,uuid,text,jsonb,numeric,numeric,text,jsonb) from public, anon, authenticated;
grant execute on function public.create_customer_order(text,text,text,text,uuid,text,jsonb,numeric,numeric,text,jsonb) to service_role;

do $do$
declare
  d text := pg_get_functiondef('public.admin_export_orders(date)'::regprocedure);
  anchor text := $q$    'delivery_address', o.delivery_address, 'branch', o.branch_name_snapshot,$q$;
begin
  if position(anchor in d) = 0 then raise exception 'Expected export columns not found'; end if;
  execute replace(d, anchor, anchor || $q$
    'delivery_house', o.delivery_house, 'delivery_area', o.delivery_area, 'delivery_landmark', o.delivery_landmark,
    'delivery_pincode', o.delivery_pincode, 'delivery_latitude', o.delivery_latitude, 'delivery_longitude', o.delivery_longitude,
    'delivery_location_source', o.delivery_location_source,$q$);
end $do$;

-- Delivery dates, bulk products, and the 31 December 2026 prices and hours -----------
-- delivery_date: the day the owner agrees with the customer. Empty until the owner sets it in the dashboard.
alter table public.orders
  add column delivery_date date,
  add column is_bulk boolean not null default false,
  add constraint orders_delivery_date_check check (delivery_date is null or order_type = 'ONLINE DELIVERY');
create index orders_delivery_date_idx on public.orders(delivery_date) where delivery_date is not null;
-- Bulk products have their own price and a minimum quantity. They never change the price of regular items.
alter table public.products
  add column is_bulk boolean not null default false,
  add column min_quantity integer not null default 1 check (min_quantity between 1 and 500);

do $do$
declare
  d text := pg_get_functiondef('public.create_customer_order(text,text,text,text,uuid,text,jsonb,numeric,numeric,text,jsonb)'::regprocedure);
  pair text[];
begin
  foreach pair slice 1 in array array[
    [$q$    if v_qty is null or v_qty < 1 or v_qty > 50 then raise exception 'Invalid quantity'; end if;$q$,
     $q$    if v_qty is null or v_qty < 1 then raise exception 'Invalid quantity'; end if;$q$],
    [$q$    if not found then raise exception 'A product is no longer available'; end if;$q$,
     $q$    if not found then raise exception 'A product is no longer available'; end if;
    if v_qty > (case when v_product.is_bulk then 500 else 50 end) then raise exception 'Invalid quantity'; end if;
    if v_qty < v_product.min_quantity then raise exception 'The minimum order for % is %.', v_product.name, v_product.min_quantity; end if;
    v_bulk := v_bulk or v_product.is_bulk;$q$],
    [$q$  v_hours jsonb;$q$, $q$  v_hours jsonb;
  v_bulk boolean := false;$q$],
    [$q$coalesce(v_product.price_200ml, 99.00)$q$, $q$coalesce(v_product.price_200ml, v_product.price)$q$],
    [$q$delivery_longitude, delivery_location_source)$q$, $q$delivery_longitude, delivery_location_source, is_bulk)$q$],
    [$q$v_place->>'source')$q$, $q$v_place->>'source', v_bulk)$q$]
  ] loop
    if position(pair[1] in d) = 0 then raise exception 'Expected text not found: %', pair[1]; end if;
    d := replace(d, pair[1], pair[2]);
  end loop;
  execute d;
end $do$;

update public.products set price = 150, price_200ml = 130, updated_at = now() where id = '11111111-1111-4111-8111-111111111111';
update public.branches set name = 'Park Street', address = 'Beside Starbucks, Park Street, Kolkata, West Bengal',
  opening_hours = 'Open 4:30 PM – 8:00 PM · Closed Tuesdays & Fridays',
  weekly_hours = '{"closed_days":[2,5],"slots":[["16:30","20:00"]]}', updated_at = now()
  where name = 'Kolkata';
update public.branches set opening_hours = 'Open 8:00 AM – 1:00 PM, 9:30 PM – 11:30 PM · Closed Tuesdays & Fridays',
  weekly_hours = '{"closed_days":[2,5],"slots":[["08:00","13:00"],["21:30","23:30"]]}', updated_at = now()
  where name = 'Howrah';

insert into public.products(id, name, description, price, published, available, is_bulk, min_quantity) values
 ('22222222-2222-4222-8222-222222222222', 'Event Special Tiramisù Box', 'Our event price for parties, weddings and celebrations.', 35, true, true, true, 20);

-- Event Special: Rs 35 per box, minimum 25, no maximum. Regular items keep their limit of 50 per line.
alter table public.products drop constraint products_min_quantity_check, add constraint products_min_quantity_check check (min_quantity >= 1);
update public.products set price = 35, min_quantity = 25, updated_at = now() where id = '22222222-2222-4222-8222-222222222222';
do $do$
declare
  d text := pg_get_functiondef('public.create_customer_order(text,text,text,text,uuid,text,jsonb,numeric,numeric,text,jsonb)'::regprocedure);
  old_line text := $q$if v_qty > (case when v_product.is_bulk then 500 else 50 end) then$q$;
begin
  if position(old_line in d) = 0 then raise exception 'Expected quantity check not found'; end if;
  execute replace(d, old_line, $q$if v_qty > 50 and not v_product.is_bulk then$q$);
end $do$;
