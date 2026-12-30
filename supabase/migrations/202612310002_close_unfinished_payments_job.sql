-- Every 10 minutes, if an online order has waited over 30 minutes for payment, ask the order service to
-- check it with Razorpay and close it. For another project, replace the address and use its public (anon) key.
create extension if not exists pg_cron;
create extension if not exists pg_net;
select cron.schedule('close-unfinished-payments', '*/10 * * * *', $job$
  select net.http_post(
    url := 'https://hmpozmsjlbtunnnkowow.supabase.co/functions/v1/spidy-order-api',
    headers := '{"Content-Type":"application/json","Authorization":"Bearer PUBLIC_ANON_KEY"}'::jsonb,
    body := '{"action":"settle_old_payments"}'::jsonb,
    timeout_milliseconds := 20000)
  where exists (select 1 from public.orders where payment_method = 'online' and payment_status = 'pending' and status = 'pending' and created_at < now() - interval '30 minutes')
$job$);
