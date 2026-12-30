import "jsr:@supabase/functions-js/edge-runtime.d.ts";

const SUPABASE_URL = Deno.env.get("SUPABASE_URL") ?? "";
const RAZORPAY_WEBHOOK_SECRET = (Deno.env.get("RAZORPAY_WEBHOOK_SECRET") ?? "").trim();

function getServiceRoleKey(): string {
  const legacy = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");
  if (legacy) return legacy;
  const raw = Deno.env.get("SUPABASE_SECRET_KEYS");
  if (raw) {
    try {
      const keys = JSON.parse(raw) as Record<string, string>;
      if (keys.default) return keys.default;
      if (keys.service_role) return keys.service_role;
    } catch {
      // Use the clear error below if the runtime has no usable server key.
    }
  }
  throw new Error("Supabase server key is not configured for this function.");
}
const SERVICE_KEY = getServiceRoleKey();

function json(body: unknown, status = 200): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { "Content-Type": "application/json; charset=utf-8" },
  });
}

async function dbRequest(path: string, init: RequestInit = {}): Promise<Response> {
  return fetch(SUPABASE_URL + "/rest/v1/" + path, {
    ...init,
    headers: {
      apikey: SERVICE_KEY,
      Authorization: "Bearer " + SERVICE_KEY,
      "Content-Type": "application/json",
      ...(init.headers ?? {}),
    },
  });
}

async function callDatabase(name: string, values: Record<string, unknown>) {
  const response = await dbRequest("rpc/" + name, { method: "POST", body: JSON.stringify(values) });
  const result = await response.json().catch(() => null);
  if (!response.ok) throw new Error("Could not update the matching Spidy Sells order.");
  return result;
}

async function hmacHex(secret: string, message: string) {
  const key = await crypto.subtle.importKey(
    "raw",
    new TextEncoder().encode(secret),
    { name: "HMAC", hash: "SHA-256" },
    false,
    ["sign"],
  );
  const signature = await crypto.subtle.sign("HMAC", key, new TextEncoder().encode(message));
  return Array.from(new Uint8Array(signature), (byte) => byte.toString(16).padStart(2, "0")).join("");
}

function safeEqualHex(expected: string, received: string) {
  if (!/^[a-f0-9]{64}$/.test(received) || expected.length !== received.length) return false;
  let difference = 0;
  for (let i = 0; i < expected.length; i++) {
    difference |= expected.charCodeAt(i) ^ received.charCodeAt(i);
  }
  return difference === 0;
}

Deno.serve(async (req: Request) => {
  if (req.method !== "POST") return json({ ok: false, message: "Use POST for this endpoint." }, 405);
  if (!RAZORPAY_WEBHOOK_SECRET) {
    console.error("Razorpay webhook secret is not configured.");
    return json({ ok: false, message: "Webhook secret is not configured." }, 500);
  }

  const receivedSignature = (req.headers.get("x-razorpay-signature") ?? "").trim().toLowerCase();
  const rawBody = await req.text();
  const expectedSignature = await hmacHex(RAZORPAY_WEBHOOK_SECRET, rawBody);
  if (!safeEqualHex(expectedSignature, receivedSignature)) {
    console.warn("Rejected Razorpay webhook with an invalid signature.");
    return json({ ok: false, message: "Invalid webhook signature." }, 401);
  }

  let event: any;
  try {
    event = JSON.parse(rawBody);
  } catch {
    return json({ ok: false, message: "Invalid JSON body." }, 400);
  }

  const payment = event?.payload?.payment?.entity;
  if (!payment || !["payment.captured", "payment.failed"].includes(String(event?.event ?? ""))) {
    return json({ ok: true, ignored: true });
  }

  const razorpayOrderId = typeof payment.order_id === "string" ? payment.order_id : "";
  const razorpayPaymentId = typeof payment.id === "string" ? payment.id : "";
  if (!/^order_[A-Za-z0-9]+$/.test(razorpayOrderId) || !/^pay_[A-Za-z0-9]+$/.test(razorpayPaymentId)) {
    return json({ ok: true, ignored: true });
  }

  try {
    if (event.event === "payment.failed") {
      const response = await dbRequest("orders?select=id&limit=1&razorpay_order_id=eq." + razorpayOrderId);
      const rows = await response.json().catch(() => null);
      if (!response.ok || !Array.isArray(rows)) throw new Error("Could not read the matching Spidy Sells order.");
      if (!rows[0]) return json({ ok: true, ignored: true });
      return json({ ok: true, payment_status: await callDatabase("record_unpaid_online_order", { p_order_id: rows[0].id, p_result: "failed" }) });
    }

    if (payment.status !== "captured" || payment.currency !== "INR") {
      return json({ ok: false, message: "Payment details do not match the order." }, 400);
    }
    // Repeats, late payments and amount checks are handled in one database step.
    const { result } = await callDatabase("record_online_payment", {
      p_razorpay_order_id: razorpayOrderId, p_razorpay_payment_id: razorpayPaymentId, p_amount_paise: Number(payment.amount),
    });
    if (result === "not_found") {
      console.error("Verified Razorpay webhook has no matching order yet.", { razorpayOrderId });
      return json({ ok: false, message: "Matching order not found yet." }, 500);
    }
    if (result === "mismatch") {
      console.error("Captured Razorpay payment did not match the expected order amount.", { razorpayOrderId });
      return json({ ok: false, message: "Payment details do not match the order." }, 400);
    }
    if (result === "already_paid") console.error("A second captured payment was reported for an already-paid order.", { razorpayOrderId });
    return json({ ok: true, result });
  } catch (error) {
    console.error("Razorpay webhook processing failed.", error instanceof Error ? error.message : "Unknown error");
    return json({ ok: false, message: "Could not process this payment notification." }, 500);
  }
});
