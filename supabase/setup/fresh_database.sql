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

-- Customer and dashboard upgrade, 31 December 2026 ------------------------------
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
