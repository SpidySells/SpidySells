import "jsr:@supabase/functions-js/edge-runtime.d.ts";

const SUPABASE_URL = Deno.env.get("SUPABASE_URL") ?? "";
const GEOAPIFY_API_KEY_RAW = Deno.env.get("GEOAPIFY_API_KEY") ?? "";
const GEOAPIFY_API_KEY = GEOAPIFY_API_KEY_RAW.trim();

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
      // Use the clear error below if the environment does not contain a usable key.
    }
  }
  throw new Error("Supabase server key is not configured for this function.");
}

const SERVICE_KEY = getServiceRoleKey();

const corsHeaders = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};


const RAZORPAY_KEY_ID = (Deno.env.get("RAZORPAY_KEY_ID") ?? "").trim();
const RAZORPAY_KEY_SECRET = (Deno.env.get("RAZORPAY_KEY_SECRET") ?? "").trim();

function requireRazorpayCredentials() {
  if (!RAZORPAY_KEY_ID || !RAZORPAY_KEY_SECRET) {
    console.error("Live Razorpay credentials are missing from Supabase Edge Function secrets.");
    throw new Error("Online payments are not available just yet. Please choose another payment method or contact the store.");
  }
}

function razorpayAuthorization() {
  requireRazorpayCredentials();
  return `Basic ${btoa(`${RAZORPAY_KEY_ID}:${RAZORPAY_KEY_SECRET}`)}`;
}

async function razorpayRequest(path: string, init: RequestInit = {}) {
  const response = await fetch(`https://api.razorpay.com/v1/${path}`, {
    ...init,
    headers: {
      Authorization: razorpayAuthorization(),
      "Content-Type": "application/json",
      ...(init.headers ?? {}),
    },
  });
  const payload = await response.json().catch(() => null);
  if (!response.ok) {
    console.error("Razorpay API request failed", {
      path,
      status: response.status,
      code: payload?.error?.code,
    });
    if (response.status === 401) {
      throw new Error("Razorpay rejected the configured API keys. Check that the live Key ID and Key Secret match.");
    }
    throw new Error("Razorpay could not complete the payment request. Please retry or contact the store.");
  }
  return payload;
}

async function patchOrder(orderId: string, values: Record<string, unknown>) {
  const response = await dbRequest(`orders?id=eq.${encodeURIComponent(orderId)}`, {
    method: "PATCH",
    headers: { Prefer: "return=representation" },
    body: JSON.stringify(values),
  });
  const rows = await response.json().catch(() => null);
  if (!response.ok || !Array.isArray(rows) || rows.length !== 1) {
    console.error("Order payment update failed", { orderId, status: response.status });
    throw new Error("We couldn't update the order after the payment step. Please contact the store.");
  }
  return rows[0];
}

type PaymentOrder = { id: string; order_reference: string; total: number; payment_status: string; razorpay_order_id: string | null };

async function findOrders(filters: Record<string, string>, limit = 1): Promise<PaymentOrder[]> {
  const query = new URLSearchParams({ select: "id,order_reference,total,payment_status,razorpay_order_id", ...filters, limit: String(limit) });
  const response = await dbRequest(`orders?${query}`);
  const rows = await response.json().catch(() => null);
  if (!response.ok || !Array.isArray(rows)) throw new Error("We couldn't look up this order. Please contact the store.");
  return rows;
}

async function callDatabase(name: string, values: Record<string, unknown>) {
  const response = await dbRequest(`rpc/${name}`, { method: "POST", body: JSON.stringify(values) });
  const result = await response.json().catch(() => null);
  if (!response.ok) {
    console.error("Database call failed", { name, status: response.status });
    throw new Error("We couldn't update the order after the payment step. Please contact the store.");
  }
  return result;
}

// Call only with a payment Razorpay itself reports as captured. The database handles repeats and late payments.
async function recordPayment(razorpayOrderId: string, payment: any) {
  const recorded = await callDatabase("record_online_payment", {
    p_razorpay_order_id: razorpayOrderId, p_razorpay_payment_id: payment.id, p_amount_paise: Number(payment.amount),
  });
  if (!recorded?.order) throw new Error("The payment details do not match this order. Please contact the store before trying again.");
  return recorded;
}

const captureRequest = (amount: number) => ({ method: "POST", body: JSON.stringify({ amount, currency: "INR" }) });

// Decides what happened to an unfinished online order by asking Razorpay, never by trusting the browser.
async function settleUnpaidOrder(order: PaymentOrder, result: "failed" | "expired"): Promise<string> {
  if (order.razorpay_order_id) {
    const amount = Math.round(Number(order.total) * 100);
    const listed = await razorpayRequest(`orders/${encodeURIComponent(order.razorpay_order_id)}/payments`);
    const payments = (Array.isArray(listed?.items) ? listed.items : []).filter((payment: any) => Number(payment?.amount) === amount && payment?.currency === "INR");
    let payment = payments.find((item: any) => item.status === "captured") ?? payments.find((item: any) => item.status === "authorized");
    if (payment?.status === "authorized") payment = await razorpayRequest(`payments/${encodeURIComponent(payment.id)}/capture`, captureRequest(amount));
    if (payment?.status === "captured") { await recordPayment(order.razorpay_order_id, payment); return "paid"; }
  }
  return await callDatabase("record_unpaid_online_order", { p_order_id: order.id, p_result: result });
}

// The customer closed the payment window or the payment was declined.
async function closePayment(body: Record<string, unknown>) {
  const razorpayOrderId = typeof body.razorpay_order_id === "string" ? body.razorpay_order_id.trim() : "";
  const reference = typeof body.order_reference === "string" ? body.order_reference.trim().toUpperCase() : "";
  if (!/^order_[A-Za-z0-9]+$/.test(razorpayOrderId) || !/^SS-[A-F0-9]{10}$/.test(reference)) throw new Error("Order not found.");
  const [order] = await findOrders({ razorpay_order_id: `eq.${razorpayOrderId}`, order_reference: `eq.${reference}` });
  if (!order) throw new Error("Order not found.");
  return { ok: true, payment_status: await settleUnpaidOrder(order, body.declined === true ? "failed" : "expired") };
}

// Finishes online orders whose payment never arrived, for example when the customer closed the browser.
async function settleOldPayments() {
  const before = new Date(Date.now() - 30 * 60_000).toISOString();
  const orders = await findOrders({ payment_method: "eq.online", payment_status: "eq.pending", status: "eq.pending", created_at: `lt.${before}`, order: "created_at" }, 10);
  let settled = 0;
  for (const order of orders) {
    try { await settleUnpaidOrder(order, "expired"); settled++; }
    catch (error) { console.error("Could not settle an unfinished payment", order.order_reference, error instanceof Error ? error.message : ""); }
  }
  return { ok: true, settled };
}

// A one-time upload link for a review photo, only for the customer of a completed order.
async function reviewPhotoLink(body: Record<string, unknown>) {
  const extension = ({ "image/jpeg": "jpg", "image/png": "png", "image/webp": "webp" } as Record<string, string>)[String(body.type)];
  if (!extension) throw new Error("Use a JPG, PNG or WEBP image up to 5 MB.");
  const order = await callDatabase("get_customer_order_status", {
    p_order_reference: String(body.order_reference ?? ""), p_customer_phone: String(body.phone ?? ""),
  });
  if (!order || order.status !== "completed" || order.review_status) throw new Error("A photo can be added once, when reviewing a completed order.");
  const path = `${order.id}-${crypto.randomUUID()}.${extension}`;
  const response = await fetch(`${SUPABASE_URL}/storage/v1/object/upload/sign/customer-review-images/${path}`, {
    method: "POST", headers: { apikey: SERVICE_KEY, Authorization: `Bearer ${SERVICE_KEY}`, "Content-Type": "application/json" }, body: "{}",
  });
  const payload = await response.json().catch(() => null);
  const token = typeof payload?.url === "string" ? new URL(payload.url, "http://storage").searchParams.get("token") : null;
  if (!response.ok || !token) throw new Error("The photo could not be prepared. Please try again or send your review without it.");
  return { ok: true, path, token };
}

async function getExpectedRazorpaySignature(razorpayOrderId: string, razorpayPaymentId: string) {
  requireRazorpayCredentials();
  const encoder = new TextEncoder();
  const cryptoKey = await crypto.subtle.importKey(
    "raw",
    encoder.encode(RAZORPAY_KEY_SECRET),
    { name: "HMAC", hash: "SHA-256" },
    false,
    ["sign"],
  );
  const signature = await crypto.subtle.sign(
    "HMAC",
    cryptoKey,
    encoder.encode(`${razorpayOrderId}|${razorpayPaymentId}`),
  );
  return Array.from(new Uint8Array(signature), (byte) => byte.toString(16).padStart(2, "0")).join("");
}

function safeSignatureEquals(expected: string, received: string) {
  if (expected.length !== received.length) return false;
  let difference = 0;
  for (let i = 0; i < expected.length; i++) {
    difference |= expected.charCodeAt(i) ^ received.charCodeAt(i);
  }
  return difference === 0;
}

async function verifyRazorpayPayment(body: Record<string, unknown>) {
  requireRazorpayCredentials();
  const razorpayOrderId = typeof body.razorpay_order_id === "string" ? body.razorpay_order_id.trim() : "";
  const razorpayPaymentId = typeof body.razorpay_payment_id === "string" ? body.razorpay_payment_id.trim() : "";
  const receivedSignature = typeof body.razorpay_signature === "string" ? body.razorpay_signature.trim().toLowerCase() : "";
  if (!/^order_[A-Za-z0-9]+$/.test(razorpayOrderId) || !/^pay_[A-Za-z0-9]+$/.test(razorpayPaymentId) || !/^[a-f0-9]{64}$/.test(receivedSignature)) {
    throw new Error("Razorpay returned an incomplete payment response. Do not retry the payment yet; contact the store if money was debited.");
  }

  const [order] = await findOrders({ razorpay_order_id: `eq.${razorpayOrderId}` });
  if (!order) throw new Error("We couldn't match this Razorpay payment to a Spidy Sells order.");
  const expectedPaise = Math.round(Number(order.total) * 100);
  if (!Number.isSafeInteger(expectedPaise) || expectedPaise <= 0) {
    throw new Error("This order has an invalid amount. Please contact the store.");
  }

  const expectedSignature = await getExpectedRazorpaySignature(razorpayOrderId, razorpayPaymentId);
  if (!safeSignatureEquals(expectedSignature, receivedSignature)) {
    throw new Error("Payment verification failed. The store has not marked this order as paid.");
  }

  let payment = await razorpayRequest(`payments/${encodeURIComponent(razorpayPaymentId)}`);
  if (payment?.order_id !== razorpayOrderId || Number(payment?.amount) !== expectedPaise || payment?.currency !== "INR") {
    throw new Error("The payment details do not match this order. Please contact the store before trying again.");
  }

  if (payment.status === "authorized") {
    try {
      payment = await razorpayRequest(`payments/${encodeURIComponent(razorpayPaymentId)}/capture`, captureRequest(expectedPaise));
    } catch {
      // An auto-capture setting or retry may race this request. Re-fetch the payment
      // and accept it only if Razorpay confirms that it is captured.
      payment = await razorpayRequest(`payments/${encodeURIComponent(razorpayPaymentId)}`);
    }
  }

  if (payment.status !== "captured") {
    throw new Error("Razorpay has not confirmed a captured payment yet. Your order is not confirmed; contact the store if money was debited.");
  }

  const recorded = await recordPayment(razorpayOrderId, payment);
  if (recorded.result === "already_paid") throw new Error("This order has already been paid using a different payment. Please contact the store.");
  return { ...recorded.order, ok: true, razorpay_payment_id: razorpayPaymentId };
}

function json(body: unknown, status = 200): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { ...corsHeaders, "Content-Type": "application/json; charset=utf-8" },
  });
}

function isUuid(value: unknown): value is string {
  return typeof value === "string" &&
    /^[0-9a-f]{8}-[0-9a-f]{4}-[1-5][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i.test(value);
}

async function dbRequest(path: string, init: RequestInit = {}): Promise<Response> {
  return fetch(`${SUPABASE_URL}/rest/v1/${path}`, {
    ...init,
    headers: {
      apikey: SERVICE_KEY,
      Authorization: `Bearer ${SERVICE_KEY}`,
      "Content-Type": "application/json",
      ...(init.headers ?? {}),
    },
  });
}

async function getBranch(branchId: string) {
  const url = new URL(`${SUPABASE_URL}/rest/v1/branches`);
  url.searchParams.set("id", `eq.${branchId}`);
  url.searchParams.set("select", "id,name,address,active,delivery_enabled,takeaway_enabled");
  url.searchParams.set("limit", "1");
  const response = await dbRequest(url.pathname.replace("/rest/v1/", "") + url.search);
  if (!response.ok) throw new Error("Could not verify the selected store location.");
  const rows = await response.json();
  const branch = rows?.[0];
  if (!branch || !branch.active) throw new Error("This store location is unavailable.");
  return branch;
}

async function deliveryAllowed(): Promise<boolean> {
  const url = new URL(`${SUPABASE_URL}/rest/v1/business_settings`);
  url.searchParams.set("select", "delivery_enabled");
  url.searchParams.set("delivery_enabled", "eq.true");
  url.searchParams.set("limit", "1");
  const response = await dbRequest(url.pathname.replace("/rest/v1/", "") + url.search);
  if (!response.ok) throw new Error("Could not verify delivery settings.");
  const rows = await response.json();
  return rows.length > 0;
}

function deliveryFeeFromMeters(distanceMeters: number): number {
  // ₹15 per kilometre, rounded up to the nearest whole rupee. There is no maximum distance.
  // Multiply whole metres first: dividing first can round 16.6 km up by an extra rupee,
  // which the database then rejects as a mismatched charge.
  return Math.ceil((distanceMeters * 15) / 1_000);
}

type DeliveryPoint = { lat: number; lon: number };
type DeliveryDetails = {
  house: string;
  area: string;
  landmark: string;
  pincode: string;
  // Set when the customer shared their location or placed a map pin. This is the delivery destination.
  point: (DeliveryPoint & { source: "gps" | "pin" }) | null;
};

function readPoint(value: any): DeliveryPoint {
  const lat = typeof value?.lat === "number" ? value.lat : NaN;
  const lon = typeof value?.lon === "number" ? value.lon : NaN;
  // India, matching the address search. Not a delivery distance limit.
  if (!(lat >= 6 && lat <= 38 && lon >= 68 && lon <= 98)) {
    throw new Error("That location is outside India. Please move the pin or type your address.");
  }
  return { lat: Math.round(lat * 1e6) / 1e6, lon: Math.round(lon * 1e6) / 1e6 };
}

function readDelivery(value: any): DeliveryDetails {
  const field = (name: string, max: number) => {
    const text = typeof value?.[name] === "string" ? value[name].trim() : "";
    if (text.length > max) throw new Error("The delivery address is too long.");
    return text;
  };
  const details = { house: field("house", 150), area: field("area", 350), landmark: field("landmark", 200), pincode: field("pincode", 10) };
  const point = value?.location
    ? { ...readPoint(value.location), source: value.location.source === "gps" ? "gps" as const : "pin" as const }
    : null;
  return { ...details, point };
}

function requireAddress(delivery: DeliveryDetails) {
  if (!delivery.house) throw new Error("Please enter your house, flat or building number.");
  if (delivery.area.length < 3) throw new Error("Please enter your street, area and city.");
  if (!/^[1-9]\d{5}$/.test(delivery.pincode)) throw new Error("Please enter a valid six-digit PIN code.");
}

function formatAddress({ house, area, landmark, pincode }: DeliveryDetails): string {
  return [house, area, landmark && `Landmark: ${landmark}`, `PIN ${pincode}`].filter(Boolean).join(", ");
}

async function reverseGeocode(value: unknown) {
  const { lat, lon } = readPoint(value);
  if (!GEOAPIFY_API_KEY) throw new Error("Address lookup is not configured yet.");
  if (!(await deliveryAllowed())) throw new Error("Delivery is currently unavailable.");
  const url = new URL("https://api.geoapify.com/v1/geocode/reverse");
  url.searchParams.set("lat", String(lat));
  url.searchParams.set("lon", String(lon));
  url.searchParams.set("format", "json");
  url.searchParams.set("lang", "en");
  url.searchParams.set("limit", "1");
  url.searchParams.set("apiKey", GEOAPIFY_API_KEY);
  const response = await fetch(url);
  const payload = await response.json().catch(() => null);
  const result = payload?.results?.[0];
  if (!response.ok || !result) {
    console.error("Geoapify reverse geocoding failed", response.status);
    throw new Error("We couldn't look up the address for this spot.");
  }
  // House numbers near a pin are often a neighbour's, so the customer always enters their own.
  const parts = [result.street, result.suburb, result.district, result.city ?? result.town ?? result.village, result.state]
    .filter((part) => typeof part === "string" && part.trim());
  const pincode = normalizePostcode(result.postcode);
  return { area: [...new Set(parts)].join(", "), pincode: /^[1-9]\d{5}$/.test(pincode) ? pincode : "" };
}

function normalizePostcode(value: unknown): string {
  return String(value ?? "").replace(/\D/g, "");
}

// Words that say little about where a place is.
const commonWords = new Set("road street lane avenue marg sarani near opposite beside behind building house flat floor block sector india west bengal kolkata howrah the and".split(" "));
const placeWords = (text: string) => [...new Set(text.toLowerCase().split(/[^\p{L}\p{N}]+/u).filter((word) => word.length > 2 && !/^\d+$/.test(word) && !commonWords.has(word)))];

// Share of the customer's own place words found in a result. Geoapify's rating alone is not reliable here:
// it can call an unrelated place a "full match".
function wordMatch(result: any, words: string[]): number {
  if (!words.length) return 0;
  const found = new Set(placeWords([result?.name, result?.street, result?.suburb, result?.district, result?.formatted].filter(Boolean).join(" ")));
  return words.filter((word) => found.has(word)).length / words.length;
}

function geocodeScore(result: any): number {
  const rank = result?.rank ?? {};
  const matchPriority: Record<string, number> = {
    full_match: 5,
    match_by_building: 4,
    inner_part: 3,
    match_by_street: 2,
    match_by_postcode: 1,
    match_by_city_or_district: 0,
  };
  return (matchPriority[String(rank.match_type ?? "")] ?? 0) * 10
    + Number(rank.confidence ?? 0) * 2
    + Number(rank.confidence_street_level ?? 0)
    + Number(rank.confidence_building_level ?? 0);
}

async function searchPlaces(params: Record<string, string>, bias?: DeliveryPoint) {
  const url = new URL("https://api.geoapify.com/v1/geocode/search");
  for (const [name, value] of Object.entries({ format: "json", filter: "countrycode:in", lang: "en", ...params })) url.searchParams.set(name, value);
  if (bias) url.searchParams.set("bias", `proximity:${bias.lon},${bias.lat}`);
  url.searchParams.set("apiKey", GEOAPIFY_API_KEY);
  const response = await fetch(url);
  const payload = await response.json().catch(() => null);
  if (!response.ok) {
    console.error("Geoapify geocoding failed", response.status, typeof payload?.message === "string" ? payload.message : "");
    if (response.status === 401 || response.status === 403) throw new Error("Address lookup is not available right now. Please contact the store.");
    throw new Error("The address lookup service returned an error. Please try again shortly.");
  }
  return (Array.isArray(payload?.results) ? payload.results : []).filter((match: any) =>
    Number.isFinite(Number(match?.lat)) && Number.isFinite(Number(match?.lon)));
}

// Finds a typed address. areaOnly means nothing recognisable was found, so this is just the PIN code area.
async function geocodeAddress(address: { house: string; area: string; pincode: string; rest: string } | string, bias?: DeliveryPoint) {
  if (typeof address === "string") {
    const [match] = (await searchPlaces({ text: address, limit: "10" })).sort((a: any, b: any) => geocodeScore(b) - geocodeScore(a));
    if (!match) throw new Error("We could not locate that address.");
    return { lat: Number(match.lat), lon: Number(match.lon), areaOnly: false, formatted: String(match.formatted ?? "") };
  }
  const { house, area, pincode, rest } = address;
  const words = placeWords(`${house} ${area}`);
  const inPincode = (matches: any[]) => matches.filter((match) => normalizePostcode(match?.postcode) === pincode);
  let matches = inPincode(await searchPlaces({ text: `${house}, ${area}, ${rest}`, limit: "10" }, bias));
  // House and building names often confuse the search. Try the street and area alone when little was recognised.
  if (!matches.some((match) => wordMatch(match, words) >= 0.5)) {
    matches = [...matches, ...inPincode(await searchPlaces({ text: `${area}, ${rest}`, limit: "10" }, bias))];
  }
  const best = matches.map((match) => ({ match, words: wordMatch(match, words) }))
    .sort((a, b) => (b.words - a.words) * 60 + geocodeScore(b.match) - geocodeScore(a.match))[0];
  if (best?.words > 0) {
    return { lat: Number(best.match.lat), lon: Number(best.match.lon), areaOnly: false, formatted: String(best.match.formatted ?? "") };
  }
  const areas = inPincode(await searchPlaces({ postcode: pincode, country: "India", type: "postcode", limit: "3" }, bias));
  if (!areas.length) throw new Error(`We couldn't find PIN code ${pincode}. Please check it, or pin your location on the map.`);
  return { lat: Number(areas[0].lat), lon: Number(areas[0].lon), areaOnly: true, formatted: "" };
}

// Exact shop positions, confirmed by the owner. Address search placed the Howrah shop kilometres away.
// If a branch's address is edited in the dashboard, its position here must be updated too;
// until then that branch is looked up by its new address.
const shopLocations: Record<string, DeliveryPoint & { address: string }> = {
  "6717fc21-6705-4859-aa49-e84c6255d50a": {
    address: "Bankra Kabar Para, Life Line Pharmacy, Howrah, West Bengal", lat: 22.611094, lon: 88.275723,
  },
  "b9534271-fef7-4de3-adb7-3f3ffa5ddbe5": {
    address: "Beside Starbucks, Park Street, Kolkata, West Bengal", lat: 22.552341, lon: 88.353385,
  },
};

function shopLocation(branch: { id: string; address: string }): DeliveryPoint | null {
  const shop = shopLocations[branch.id];
  const plain = (text: string) => text.toLowerCase().replace(/[^a-z0-9]/g, "");
  return shop && plain(shop.address) === plain(branch.address) ? { lat: shop.lat, lon: shop.lon } : null;
}

// The branches rarely move, so look each one up once per running copy of this function.
const branchPoints = new Map<string, DeliveryPoint>();

async function getQuote(branchId: string, delivery: DeliveryDetails) {
  if (!SUPABASE_URL || !SERVICE_KEY) throw new Error("Server configuration is incomplete.");
  if (!GEOAPIFY_API_KEY) throw new Error("Free delivery routing is not configured yet. The store owner needs to add GEOAPIFY_API_KEY in Supabase secrets.");
  if (!isUuid(branchId)) throw new Error("Please select a valid store location.");
  if (!delivery.point) requireAddress(delivery);

  const branch = await getBranch(branchId);
  if (!branch.delivery_enabled) throw new Error("Delivery is not available from this store location.");
  if (!(await deliveryAllowed())) throw new Error("Delivery is currently unavailable. Please choose takeaway.");

  // The branch address already contains its locality/city/state; avoid duplicating it,
  // because that can make geocoding match an unintended place.
  const origin = shopLocation(branch) ?? branchPoints.get(branch.address) ?? await geocodeAddress(branch.address);
  branchPoints.set(branch.address, origin);
  const { house, area, pincode, point } = delivery;
  // PIN codes 700-743 are West Bengal, except 737 (Sikkim). Other states are looked up as typed.
  const state = /^7([0-3]|4[0-3])/.test(pincode) && !pincode.startsWith("737") ? ", West Bengal" : "";
  const destination = point
    ? { ...point, areaOnly: false, formatted: "" }
    : await geocodeAddress({ house, area, pincode, rest: `${pincode}${state}, India` }, origin);

  const routeUrl = new URL("https://api.geoapify.com/v1/routing");
  routeUrl.searchParams.set("waypoints", `${origin.lat},${origin.lon}|${destination.lat},${destination.lon}`);
  routeUrl.searchParams.set("mode", "drive");
  routeUrl.searchParams.set("format", "json");
  routeUrl.searchParams.set("units", "metric");
  routeUrl.searchParams.set("apiKey", GEOAPIFY_API_KEY);

  const routeResponse = await fetch(routeUrl);
  const routePayload = await routeResponse.json().catch(() => null);
  if (!routeResponse.ok) {
    const details = typeof routePayload?.message === "string" ? routePayload.message : `HTTP ${routeResponse.status}`;
    console.error("Geoapify routing failed", routeResponse.status, details);
    if (routeResponse.status === 401) {
      console.error("Geoapify auth diagnostics (key value omitted)", {
        configured: GEOAPIFY_API_KEY.length > 0,
        length: GEOAPIFY_API_KEY.length,
        surroundingWhitespaceWasTrimmed: GEOAPIFY_API_KEY_RAW !== GEOAPIFY_API_KEY,
      });
      throw new Error("Geoapify rejected the server's configured API credential (401). This is not an address problem. The server has recorded safe diagnostics without exposing the key.");
    }
    if (routeResponse.status === 403) {
      throw new Error("Geoapify denied the routing request. Check the API key restrictions in the Geoapify dashboard.");
    }
    throw new Error("The driving-route service returned an error. Please try again shortly.");
  }

  const distanceMeters = Math.round(Number(routePayload?.results?.[0]?.distance ?? NaN));
  if (!Number.isFinite(distanceMeters) || distanceMeters < 0) {
    throw new Error("No driving route was found to that location. Please move the pin to the nearest road, or contact us on WhatsApp.");
  }

  return {
    branchId: branch.id,
    branchName: branch.name,
    distanceMeters,
    distanceKm: distanceMeters / 1000,
    deliveryCharge: deliveryFeeFromMeters(distanceMeters),
    // Only the PIN code area was found.
    distanceApproximate: destination.areaOnly,
    // Address search can be wrong, so a typed address is an estimate until the customer checks it on the map.
    locationConfirmed: Boolean(point),
    matchedAddress: destination.formatted,
    destination: { lat: destination.lat, lon: destination.lon, source: point?.source ?? "address" },
  };
}
Deno.serve(async (req: Request) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: corsHeaders });
  if (req.method !== "POST") return json({ ok: false, message: "Use POST for this request." }, 405);

  let body: Record<string, unknown>;
  try {
    body = await req.json();
  } catch {
    return json({ ok: false, message: "Request body must be valid JSON." }, 400);
  }

  const action = body.action;
  if (action === "verify_razorpay_payment") {
    try {
      return json(await verifyRazorpayPayment(body));
    } catch (error) {
      return json({
        ok: false,
        message: error instanceof Error ? error.message : "We couldn't verify the payment. Please contact the store.",
      }, 400);
    }
  }

  const simpleActions: Record<string, () => Promise<unknown>> = {
    close_payment: () => closePayment(body),
    settle_old_payments: settleOldPayments,
    review_photo: () => reviewPhotoLink(body),
  };
  if (typeof action === "string" && Object.hasOwn(simpleActions, action)) {
    try {
      return json(await simpleActions[action]());
    } catch (error) {
      return json({ ok: false, message: error instanceof Error ? error.message : "Please try again." });
    }
  }

  if (action === "reverse_geocode") {
    try {
      return json({ ok: true, ...(await reverseGeocode(body.location)) });
    } catch (error) {
      return json({ ok: false, message: error instanceof Error ? error.message : "We couldn't look up that address." });
    }
  }

  if (action === "quote") {
    try {
      const quote = await getQuote(String(body.branchId ?? ""), readDelivery(body.delivery));
      return json({
        ok: true,
        branchId: quote.branchId,
        branchName: quote.branchName,
        distanceKm: quote.distanceKm,
        deliveryCharge: quote.deliveryCharge,
        distanceApproximate: quote.distanceApproximate,
        locationConfirmed: quote.locationConfirmed,
        matchedAddress: quote.matchedAddress,
        destination: quote.destination,
      });
    } catch (error) {
      return json({
        ok: false,
        message: error instanceof Error ? error.message : "Could not calculate the delivery charge.",
      });
    }
  }

  if (action !== "place_order") {
    return json({ ok: false, message: "Unknown action." }, 400);
  }

  try {
    const kind = body.kind;
    const branchId = body.branchId;
    const name = typeof body.name === "string" ? body.name.trim() : "";
    const phone = typeof body.phone === "string" ? body.phone.trim() : "";
    const notes = typeof body.notes === "string" ? body.notes.trim().slice(0, 1000) : "";
    const items = body.items;

    if (kind !== "pickup" && kind !== "delivery") throw new Error("Please choose takeaway or delivery.");
    const requestedPaymentMethod = body.paymentMethod;
    if (kind === "delivery" && requestedPaymentMethod !== "online") {
      throw new Error("Online delivery orders must be paid online. Cash on delivery is not available at any branch.");
    }
    if (kind === "pickup" && requestedPaymentMethod !== "online" && requestedPaymentMethod !== "cash_on_pickup") {
      throw new Error("Please choose a valid payment method for takeaway.");
    }
    if (requestedPaymentMethod === "online") requireRazorpayCredentials();
    if (!isUuid(branchId)) throw new Error("Please select a valid store location.");
    if (!name || name.length > 150) throw new Error("Please enter your name.");
    const phoneDigits = phone.replace(/\D/g, "");
    if (phoneDigits.length < 8 || phoneDigits.length > 15) throw new Error("Please enter a valid phone number.");
    if (!Array.isArray(items) || items.length < 1 || items.length > 40) throw new Error("Your bag is empty or contains too many items.");

    const branch = await getBranch(branchId);
    let quote: Awaited<ReturnType<typeof getQuote>> | null = null;
    let delivery: DeliveryDetails | null = null;
    if (kind === "pickup") {
      if (!branch.takeaway_enabled) throw new Error("Takeaway is not available at this location.");
    } else {
      delivery = readDelivery(body.delivery);
      requireAddress(delivery);
      quote = await getQuote(branchId, delivery);
    }

    const rpcParams = {
      p_order_type: kind === "pickup" ? "TAKEAWAY" : "ONLINE DELIVERY",
      p_customer_name: name,
      p_customer_phone: phone,
      p_delivery_address: delivery ? formatAddress(delivery) : null,
      p_branch_id: branchId,
      p_notes: notes || null,
      p_items: items,
      p_delivery_distance_km: quote?.distanceKm ?? null,
      p_delivery_charge: quote?.deliveryCharge ?? 0,
      p_payment_method: requestedPaymentMethod,
      p_delivery_location: delivery && quote
        ? {
          house: delivery.house,
          area: delivery.area,
          landmark: delivery.landmark,
          pincode: delivery.pincode,
          latitude: quote.destination.lat,
          longitude: quote.destination.lon,
          source: quote.destination.source,
        }
        : null,
      p_customer_key: isUuid(body.customerKey) ? body.customerKey : null,
    };

    const response = await dbRequest("rpc/create_customer_order", {
      method: "POST",
      body: JSON.stringify(rpcParams),
    });
    const result = await response.json().catch(() => null);
    if (!response.ok) {
      const message = typeof result?.message === "string"
        ? result.message
        : typeof result === "string"
          ? result
          : "We could not record this order. Please check your details and retry.";
      throw new Error(message);
    }

    if (requestedPaymentMethod === "online") {
      const internalOrderId = typeof result?.id === "string" ? result.id : "";
      const reference = typeof result?.order_reference === "string" ? result.order_reference : internalOrderId;
      const total = Number(result?.total);
      const amountPaise = Math.round(total * 100);
      if (!internalOrderId || !Number.isSafeInteger(amountPaise) || amountPaise <= 0) {
        throw new Error("We couldn't prepare a valid order total for payment. Please contact the store.");
      }

      await patchOrder(internalOrderId, {
        status: "pending",
        payment_method: "online",
        payment_status: "pending",
        updated_at: new Date().toISOString(),
      });

      try {
        const razorpayOrder = await razorpayRequest("orders", {
          method: "POST",
          body: JSON.stringify({
            amount: amountPaise,
            currency: "INR",
            receipt: reference.slice(0, 40),
            notes: { order_reference: reference, spidy_order_id: internalOrderId },
          }),
        });
        if (typeof razorpayOrder?.id !== "string" || Number(razorpayOrder?.amount) !== amountPaise || razorpayOrder?.currency !== "INR") {
          throw new Error("Razorpay returned an invalid payment order. Please retry or contact the store.");
        }
        await patchOrder(internalOrderId, {
          razorpay_order_id: razorpayOrder.id,
          updated_at: new Date().toISOString(),
        });
        return json({
          ok: true,
          ...result,
          status: "pending",
          payment_method: "online",
          payment_status: "pending",
          razorpay_key_id: RAZORPAY_KEY_ID,
          razorpay_order_id: razorpayOrder.id,
          razorpay_amount: amountPaise,
          razorpay_currency: "INR",
          distance_meters: quote?.distanceMeters ?? null,
          delivery_distance_km: quote?.distanceKm ?? null,
          distance_approximate: quote?.distanceApproximate ?? false,
        });
      } catch (paymentError) {
        await patchOrder(internalOrderId, {
          status: "cancelled",
          payment_status: "failed",
          updated_at: new Date().toISOString(),
        }).catch(() => undefined);
        throw paymentError;
      }
    }

    return json({
      ok: true,
      ...result,
      distance_meters: quote?.distanceMeters ?? null,
      delivery_distance_km: quote?.distanceKm ?? null,
      distance_approximate: quote?.distanceApproximate ?? false,
    });
  } catch (error) {
    const message = error instanceof Error ? error.message : "We could not record this order. Please retry.";
    return json({ ok: false, message }, 400);
  }
});
