import { createPrivateKey, sign } from "node:crypto";

const origin = "https://api.appstoreconnect.apple.com";
const bundleId = "black.velora.app";
const { ASC_KEY_P8, ASC_KEY_ID, ASC_ISSUER_ID } = process.env;
const key = createPrivateKey(ASC_KEY_P8);

function token() {
  const now = Math.floor(Date.now() / 1000);
  const encoded = [
    { alg: "ES256", kid: ASC_KEY_ID, typ: "JWT" },
    { iss: ASC_ISSUER_ID, iat: now, exp: now + 300, aud: "appstoreconnect-v1" }
  ].map((value) => Buffer.from(JSON.stringify(value)).toString("base64url")).join(".");
  return `${encoded}.${sign("sha256", Buffer.from(encoded), {
    key, dsaEncoding: "ieee-p1363"
  }).toString("base64url")}`;
}

async function get(path) {
  const url = new URL(path, origin);
  if (url.origin !== origin) throw new Error("App Store Connect returned a different origin.");
  const response = await fetch(url, {
    headers: { Authorization: `Bearer ${token()}` },
    redirect: "error",
    signal: AbortSignal.timeout(15_000)
  });
  if (!response.ok) throw new Error(`${url.pathname} returned HTTP ${response.status}`);
  return response.json();
}

async function all(path) {
  const records = [];
  while (path) {
    const page = await get(path);
    records.push(...page.data);
    path = page.links?.next;
  }
  return records;
}

async function check(label, operation) {
  try {
    console.log(JSON.stringify({ label, data: await operation() }));
  } catch (error) {
    console.log(JSON.stringify({ label, pending: error.message }));
  }
}

const apps = await all(`/v1/apps?filter[bundleId]=${bundleId}`);
const app = apps.find(({ attributes }) => attributes.bundleId === bundleId);
if (!app) throw new Error("Velora was not visible to the existing App Store Connect integration.");

await check("age rating and privacy policy URL", async () => {
  const infos = await all(`/v1/apps/${app.id}/appInfos`);
  return Promise.all(infos.map(async ({ id, attributes }) => {
    const [declaration, localizations] = await Promise.all([
      get(`/v1/appInfos/${id}/ageRatingDeclaration`),
      all(`/v1/appInfos/${id}/appInfoLocalizations`)
    ]);
    return {
      state: attributes.state ?? attributes.appStoreState,
      ageRating: attributes.appStoreAgeRating,
      ageRatingOverride: declaration.data.attributes.ageRatingOverrideV2
        ?? declaration.data.attributes.ageRatingOverride,
      privacyPolicyURLs: localizations.map(({ attributes }) => ({
        locale: attributes.locale, url: attributes.privacyPolicyUrl ?? null
      }))
    };
  }));
});

await check("Velora Pro subscriptions and currently active introductory offers", async () => {
  const groups = await all(`/v1/apps/${app.id}/subscriptionGroups`);
  const subs = (await Promise.all(groups.map(({ id }) => all(`/v1/subscriptionGroups/${id}/subscriptions`)))).flat();
  const today = new Date().toISOString().slice(0, 10);
  return Promise.all(subs.filter(({ attributes }) => /^velora\.pro\./.test(attributes.productId)).map(async ({ id, attributes }) => {
    const offers = await all(`/v1/subscriptions/${id}/introductoryOffers`);
    const active = offers.filter(({ attributes: offer }) => (!offer.startDate || offer.startDate <= today)
      && (!offer.endDate || offer.endDate >= today));
    const periods = new Map();
    for (const { attributes: offer } of active) {
      const period = [offer.offerMode, offer.duration, offer.numberOfPeriods].join(" ");
      periods.set(period, (periods.get(period) ?? 0) + 1);
    }
    return { productId: attributes.productId, state: attributes.state, activeOfferRecords: Object.fromEntries(periods) };
  }));
});
