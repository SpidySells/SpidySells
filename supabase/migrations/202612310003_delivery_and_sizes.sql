alter table public.products add column price_250ml numeric(10,2) check(price_250ml>=0);
do $guard$ begin
if (select pg_get_functiondef(oid) from pg_proc where pronamespace='public'::regnamespace and proname='create_customer_order') is distinct from $prior$CREATE OR REPLACE FUNCTION public.create_customer_order(p_order_type text, p_customer_name text, p_customer_phone text, p_delivery_address text, p_branch_id uuid, p_notes text, p_items jsonb, p_delivery_distance_km numeric, p_delivery_charge numeric DEFAULT 0, p_payment_method text DEFAULT 'online'::text, p_delivery_location jsonb DEFAULT NULL::jsonb, p_customer_key uuid DEFAULT NULL::uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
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
  v_hours jsonb;
  v_bulk boolean := false;
  v_place jsonb := case when p_order_type = 'ONLINE DELIVERY' then p_delivery_location end;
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
  v_hours := public.branch_hours_status(v_branch.weekly_hours, now());
  if not (v_hours->>'open')::boolean then
    raise exception '% is closed right now. %', v_branch.name,
      coalesce('It opens on ' || (v_hours->>'next') || '.', 'Please choose another branch.');
  end if;
  if p_order_type = 'TAKEAWAY' and not v_branch.takeaway_enabled then raise exception 'Takeaway is not available at this location'; end if;

  if p_order_type = 'ONLINE DELIVERY' then
    if not v_branch.delivery_enabled then raise exception 'Delivery is not available at this location'; end if;
    if not exists (select 1 from public.business_settings where delivery_enabled) then raise exception 'Online delivery is not configured'; end if;
    if p_delivery_distance_km is null or p_delivery_distance_km < 0 then raise exception 'A valid driving distance is required'; end if;
    if p_delivery_location->>'latitude' is null or p_delivery_location->>'longitude' is null
      or length(trim(coalesce(p_delivery_location->>'house',''))) < 1 or p_delivery_location->>'pincode' is null then
      raise exception 'Please add your house number, PIN code and delivery location';
    end if;
    v_delivery := ceil(p_delivery_distance_km * 15);
    if coalesce(p_delivery_charge, -1) <> v_delivery then raise exception 'Delivery charge does not match the driving distance'; end if;
  end if;

  for v_item in select * from jsonb_array_elements(p_items) loop
    v_qty := (v_item->>'quantity')::integer;
    if v_qty is null or v_qty < 1 then raise exception 'Invalid quantity'; end if;
    select * into v_product from public.products where id = (v_item->>'product_id')::uuid and published and available;
    if not found then raise exception 'A product is no longer available'; end if;
    if v_qty > 50 and not v_product.is_bulk then raise exception 'Invalid quantity'; end if;
    if v_qty < v_product.min_quantity then raise exception 'The minimum order for % is %.', v_product.name, v_product.min_quantity; end if;
    v_bulk := v_bulk or v_product.is_bulk;
    if not exists (select 1 from public.branch_product_stock s where s.product_id = v_product.id and s.branch_id = p_branch_id and s.status = 'in_stock') then
      raise exception 'Product "%" is out of stock at this location. Please check other location to order.', v_product.name;
    end if;
    v_name := v_product.name;
    v_price := v_product.price;
    -- Classic Tiramisu sizes: 300 ml uses price, 200 ml uses price_200ml.
    if v_product.id = '11111111-1111-4111-8111-111111111111'::uuid then
      v_size := coalesce(v_item->>'variant_ml', '300');
      if v_size not in ('200','300') then raise exception 'Please select a valid Classic Tiramisu size'; end if;
      v_price := case v_size when '200' then coalesce(v_product.price_200ml, v_product.price) else v_product.price end;
      v_name := v_product.name || ' (' || v_size || ' ml)';
    elsif v_item ? 'variant_ml' then
      raise exception 'Invalid product variant';
    end if;
    v_subtotal := v_subtotal + v_price * v_qty;
    v_lines := v_lines || jsonb_build_object('product_id', v_product.id, 'name', v_name, 'qty', v_qty, 'price', v_price);
  end loop;

  insert into public.orders(order_type, customer_name, customer_phone, delivery_address, branch_id, branch_name_snapshot, notes,
    subtotal, delivery_charge, delivery_distance_km, total, status, payment_method, payment_status,
    delivery_house, delivery_area, delivery_landmark, delivery_pincode, delivery_latitude, delivery_longitude, delivery_location_source, is_bulk, customer_key)
  values (p_order_type, trim(p_customer_name), trim(p_customer_phone),
    case when p_order_type = 'ONLINE DELIVERY' then trim(p_delivery_address) end,
    p_branch_id, v_branch.name, nullif(trim(coalesce(p_notes,'')), ''),
    v_subtotal, v_delivery, case when p_order_type = 'ONLINE DELIVERY' then p_delivery_distance_km end, v_subtotal + v_delivery,
    case when p_payment_method = 'online' then 'pending' else 'confirmed' end, p_payment_method, 'pending',
    nullif(trim(v_place->>'house'), ''), nullif(trim(v_place->>'area'), ''), nullif(trim(v_place->>'landmark'), ''), v_place->>'pincode',
    (v_place->>'latitude')::numeric, (v_place->>'longitude')::numeric, v_place->>'source', v_bulk, p_customer_key)
  returning * into v_order;

  insert into public.order_items(order_id, product_id, product_name_snapshot, quantity, unit_price, line_total)
  select v_order.id, (l->>'product_id')::uuid, l->>'name', (l->>'qty')::integer, (l->>'price')::numeric, (l->>'price')::numeric * (l->>'qty')::integer
  from jsonb_array_elements(v_lines) l;
  perform public.hold_order_stock(v_order.id, false);
  insert into public.order_status_history(order_id, old_status, new_status) values (v_order.id, null, v_order.status);

  return public.customer_order_json(v_order);
end $function$
$prior$ then raise exception 'Order function changed'; end if;
update public.products set price=130,price_200ml=99,price_250ml=110,updated_at=now() where id='11111111-1111-4111-8111-111111111111' and price=150 and price_200ml=130;
if not found then raise exception 'Check product'; end if;
update public.branches set takeaway_enabled=false where id='b9534271-fef7-4de3-adb7-3f3ffa5ddbe5' and name='Park Street';
if not found then raise exception 'Check branch'; end if;
if not exists(select from public.business_settings where delivery_enabled) then update public.business_settings set delivery_enabled=true; end if;
end $guard$;
CREATE OR REPLACE FUNCTION public.create_customer_order(p_order_type text, p_customer_name text, p_customer_phone text, p_delivery_address text, p_branch_id uuid, p_notes text, p_items jsonb, p_delivery_distance_km numeric, p_delivery_charge numeric DEFAULT 0, p_payment_method text DEFAULT 'online'::text, p_delivery_location jsonb DEFAULT NULL::jsonb, p_customer_key uuid DEFAULT NULL::uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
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
  v_hours jsonb;
  v_bulk boolean := false;
  v_place jsonb := case when p_order_type = 'ONLINE DELIVERY' then p_delivery_location end;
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
  v_hours := public.branch_hours_status(v_branch.weekly_hours, now());
  if p_order_type = 'TAKEAWAY' and not (v_hours->>'open')::boolean then
    raise exception '% is closed right now. %', v_branch.name,
      coalesce('It opens on ' || (v_hours->>'next') || '.', 'Please choose another branch.');
  end if;
  if p_order_type = 'TAKEAWAY' and not v_branch.takeaway_enabled then raise exception 'Takeaway is not available at this location'; end if;

  if p_order_type = 'ONLINE DELIVERY' then
    if not v_branch.delivery_enabled then raise exception 'Delivery is not available at this location'; end if;
    if not exists (select 1 from public.business_settings where delivery_enabled) then raise exception 'Online delivery is not configured'; end if;
    if p_delivery_distance_km is null or p_delivery_distance_km < 0 then raise exception 'A valid driving distance is required'; end if;
    if p_delivery_location->>'latitude' is null or p_delivery_location->>'longitude' is null
      or length(trim(coalesce(p_delivery_location->>'house',''))) < 1 or p_delivery_location->>'pincode' is null then
      raise exception 'Please add your house number, PIN code and delivery location';
    end if;
    v_delivery := ceil(p_delivery_distance_km * 15);
    if coalesce(p_delivery_charge, -1) <> v_delivery then raise exception 'Delivery charge does not match the driving distance'; end if;
  end if;

  for v_item in select * from jsonb_array_elements(p_items) loop
    v_qty := (v_item->>'quantity')::integer;
    if v_qty is null or v_qty < 1 then raise exception 'Invalid quantity'; end if;
    select * into v_product from public.products where id = (v_item->>'product_id')::uuid and published and available;
    if not found then raise exception 'A product is no longer available'; end if;
    if v_qty > 50 and not v_product.is_bulk then raise exception 'Invalid quantity'; end if;
    if v_qty < v_product.min_quantity then raise exception 'The minimum order for % is %.', v_product.name, v_product.min_quantity; end if;
    v_bulk := v_bulk or v_product.is_bulk;
    if not exists (select 1 from public.branch_product_stock s where s.product_id = v_product.id and s.branch_id = p_branch_id and s.status = 'in_stock') then
      raise exception 'Product "%" is out of stock at this location. Please check other location to order.', v_product.name;
    end if;
    v_name := v_product.name;
    v_price := v_product.price;
    -- Classic Tiramisu sizes: 300 ml uses price, 200 ml uses price_200ml.
    if v_product.id = '11111111-1111-4111-8111-111111111111'::uuid then
      v_size := coalesce(v_item->>'variant_ml', '300');
      if v_size not in ('200','250','300') then raise exception 'Please select a valid Classic Tiramisu size'; end if;
      v_price := case v_size when '200' then coalesce(v_product.price_200ml, v_product.price) when '250' then v_product.price_250ml else v_product.price end;
      if v_price is null then raise exception 'Size unavailable'; end if;
      v_name := v_product.name || ' (' || v_size || ' ml)';
    elsif v_item ? 'variant_ml' then
      raise exception 'Invalid product variant';
    end if;
    v_subtotal := v_subtotal + v_price * v_qty;
    v_lines := v_lines || jsonb_build_object('product_id', v_product.id, 'name', v_name, 'qty', v_qty, 'price', v_price);
  end loop;

  insert into public.orders(order_type, customer_name, customer_phone, delivery_address, branch_id, branch_name_snapshot, notes,
    subtotal, delivery_charge, delivery_distance_km, total, status, payment_method, payment_status,
    delivery_house, delivery_area, delivery_landmark, delivery_pincode, delivery_latitude, delivery_longitude, delivery_location_source, is_bulk, customer_key)
  values (p_order_type, trim(p_customer_name), trim(p_customer_phone),
    case when p_order_type = 'ONLINE DELIVERY' then trim(p_delivery_address) end,
    p_branch_id, v_branch.name, nullif(trim(coalesce(p_notes,'')), ''),
    v_subtotal, v_delivery, case when p_order_type = 'ONLINE DELIVERY' then p_delivery_distance_km end, v_subtotal + v_delivery,
    case when p_payment_method = 'online' then 'pending' else 'confirmed' end, p_payment_method, 'pending',
    nullif(trim(v_place->>'house'), ''), nullif(trim(v_place->>'area'), ''), nullif(trim(v_place->>'landmark'), ''), v_place->>'pincode',
    (v_place->>'latitude')::numeric, (v_place->>'longitude')::numeric, v_place->>'source', v_bulk, p_customer_key)
  returning * into v_order;

  insert into public.order_items(order_id, product_id, product_name_snapshot, quantity, unit_price, line_total)
  select v_order.id, (l->>'product_id')::uuid, l->>'name', (l->>'qty')::integer, (l->>'price')::numeric, (l->>'price')::numeric * (l->>'qty')::integer
  from jsonb_array_elements(v_lines) l;
  perform public.hold_order_stock(v_order.id, false);
  insert into public.order_status_history(order_id, old_status, new_status) values (v_order.id, null, v_order.status);

  return public.customer_order_json(v_order);
end $function$
;
