import { createHash, createPrivateKey, sign } from 'node:crypto';
import { setTimeout as delay } from 'node:timers/promises';

const { ASC_KEY_P8, ASC_KEY_ID, ASC_ISSUER_ID, MARKETING_VERSION, BUILD_NUMBER, TESTER_SHA256 } = process.env;
const appStoreUploadOnly = process.env.APP_STORE_UPLOAD_ONLY === 'true';
const appStorePreflightOnly = process.env.APP_STORE_PREFLIGHT_ONLY === 'true';
const origin = 'https://api.appstoreconnect.apple.com';
const bundle = 'black.velora.app';
const deadline = Date.now() + 26 * 60_000;

function privateSigner() {
  if (!ASC_KEY_P8 || !ASC_KEY_ID || !ASC_ISSUER_ID) throw Error('App Store Connect credentials are incomplete.');
  const key = createPrivateKey(ASC_KEY_P8);
  return () => {
    const now = Math.floor(Date.now() / 1000);
    const segments = [
      { alg: 'ES256', kid: ASC_KEY_ID, typ: 'JWT' },
      { iss: ASC_ISSUER_ID, iat: now, exp: now + 300, aud: 'appstoreconnect-v1' },
    ].map((value) => Buffer.from(JSON.stringify(value)).toString('base64url'));
    const unsigned = segments.join('.');
    const signature = sign('sha256', Buffer.from(unsigned), { key, dsaEncoding: 'ieee-p1363' });
    return `${unsigned}.${signature.toString('base64url')}`;
  };
}

function createClient(token) {
  async function request(path, body) {
    const url = new URL(path, origin);
    if (url.origin !== origin) throw Error('Invalid App Store Connect pagination URL.');
    const method = body ? 'POST' : 'GET';
    const headers = { Authorization: `Bearer ${token()}` };
    if (body) headers['Content-Type'] = 'application/json';
    const maxAttempts = body ? 1 : 4;
    for (let attempt = 1; attempt <= maxAttempts; ++attempt) {
      let response;
      try {
        response = await fetch(url, {
          method, headers, body: body ? JSON.stringify(body) : undefined,
          redirect: 'error', signal: AbortSignal.timeout(15_000),
        });
      } catch {
        if (attempt === maxAttempts) throw Error(`${method} ${url.pathname} did not return a response.`);
        await delay(1500 * attempt);
        continue;
      }
      if (response.status === 204) return null;
      if (response.ok) return response.json();
      const code = await response.json().then((json) => json.errors?.[0]?.code).catch(() => undefined);
      if (attempt === maxAttempts || ![429, 500, 502, 503, 504].includes(response.status)) {
        throw Error(`${method} ${url.pathname} returned HTTP ${response.status}${code ? ` (${code})` : ''}.`);
      }
      await delay(1500 * attempt);
    }
  }

  async function list(path, filters = {}) {
    const query = new URLSearchParams({ limit: '100', ...filters });
    const result = [];
    let next = `${path}?${query}`;
    while (next) {
      const page = await request(next);
      result.push(...page.data);
      next = page.links?.next;
    }
    return result;
  }
  return { request, list };
}

async function verifyAppStoreUpload(api, app) {
  async function releaseTrain() {
    const versions = await api.list(`/v1/apps/${app.id}/preReleaseVersions`);
    return versions.find(({ attributes }) => attributes.version === MARKETING_VERSION && attributes.platform === 'IOS');
  }

  async function findBuild(train) {
    if (!train) return undefined;
    const builds = await api.list(`/v1/preReleaseVersions/${train.id}/builds`);
    return builds.find(({ attributes }) => attributes.version === BUILD_NUMBER);
  }

  let train = await releaseTrain();
  if (appStorePreflightOnly) {
    const versions = await api.list(`/v1/apps/${app.id}/appStoreVersions`, { 'filter[platform]': 'IOS' });
    const version = versions.find(({ attributes }) => attributes.versionString === MARKETING_VERSION);
    const state = version?.attributes?.appVersionState ?? version?.attributes?.appStoreState ?? 'NO_VERSION_RECORD';
    console.log(`App Store iOS version ${MARKETING_VERSION}: ${state}.`);
    if (['READY_FOR_SALE', 'READY_FOR_DISTRIBUTION', 'REMOVED_FROM_SALE', 'DEVELOPER_REMOVED_FROM_SALE', 'REPLACED_WITH_NEW_VERSION'].includes(state)) {
      throw Error(`Apple already processed or released App Store version ${MARKETING_VERSION}, so a new build requires a newer app version.`);
    }
    if (await findBuild(train)) throw Error(`App Store Connect build ${MARKETING_VERSION} (${BUILD_NUMBER}) already exists.`);
    console.log(`App Store version and build number verified for upload: ${MARKETING_VERSION} (${BUILD_NUMBER}).`);
    return;
  }

  let lastState;
  while (Date.now() < deadline) {
    train ??= await releaseTrain();
    const build = await findBuild(train);
    const state = build?.attributes?.processingState ?? 'WAITING_FOR_UPLOAD';
    if (build?.attributes?.expired || ['FAILED', 'INVALID'].includes(state)) {
      throw Error(`Apple build state: ${state}.`);
    }
    if (state === 'VALID') {
      if (build.attributes.buildAudienceType !== 'APP_STORE_ELIGIBLE') {
        throw Error('App Store Connect did not mark this build as eligible for App Review.');
      }
      console.log(`Velora ${MARKETING_VERSION} (${BUILD_NUMBER}) is processed in App Store Connect (VALID, APP_STORE_ELIGIBLE).`);
      return;
    }
    if (state !== lastState) console.log(`Apple build processing state: ${state}`);
    lastState = state;
    await delay(20_000);
  }
  throw Error(`Timed out waiting for App Store Connect processing. Last state: ${lastState ?? 'unknown'}.`);
}

async function run() {
  if (!/^\d+\.\d+\.\d+$/.test(MARKETING_VERSION ?? '') || !/^[1-9][0-9]*$/.test(BUILD_NUMBER ?? '')
      || (!appStoreUploadOnly && !/^[a-f0-9]{64}$/.test(TESTER_SHA256 ?? ''))) {
    throw Error('Supply a Velora version, build number, and the existing tester identifier.');
  }
  const api = createClient(privateSigner());
  const [app] = await api.list('/v1/apps', { 'filter[bundleId]': bundle });
  if (app?.attributes?.bundleId !== bundle) throw Error('The Velora App Store Connect record was not found.');
  console.log('Verified the Velora App Store Connect record.');
  if (appStoreUploadOnly) {
    await verifyAppStoreUpload(api, app);
    return;
  }

  const existingInternalGroups = (await api.list(`/v1/apps/${app.id}/betaGroups`))
    .filter((group) => group.attributes.isInternalGroup === true);
  const matches = [];
  for (const group of existingInternalGroups) {
    const members = await api.list(`/v1/betaGroups/${group.id}/betaTesters`, { 'fields[betaTesters]': 'email' });
    const belongs = members.some(({ attributes }) => typeof attributes.email === 'string'
      && createHash('sha256').update(attributes.email.trim().toLowerCase()).digest('hex') === TESTER_SHA256);
    if (belongs) matches.push({ group, memberCount: members.length });
  }
  if (!matches.length) throw Error('The target account does not belong to an existing Velora internal testing group.');
  console.log('Confirmed the requested account belongs to an existing Velora internal testing group.');

  const versions = await api.list(`/v1/apps/${app.id}/preReleaseVersions`);
  const train = versions.find(({ attributes }) => attributes.version === MARKETING_VERSION && attributes.platform === 'IOS');
  if (!train) throw Error('The requested Velora iOS prerelease version was not found.');
  const ready = new Set(['READY_FOR_BETA_TESTING', 'IN_BETA_TESTING']);
  const terminal = new Set(['EXPIRED', 'MISSING_EXPORT_COMPLIANCE', 'PROCESSING_EXCEPTION']);
  let lastState;
  let triedAssignment = false;

  while (Date.now() < deadline) {
    const builds = await api.list(`/v1/preReleaseVersions/${train.id}/builds`);
    const build = builds.find(({ attributes }) => attributes.version === BUILD_NUMBER);
    let state = build?.attributes?.processingState ?? 'WAITING_FOR_UPLOAD';
    if (build?.attributes?.expired || ['FAILED', 'INVALID'].includes(state)) throw Error(`Apple build state: ${state}.`);
    if (state === 'VALID') {
      if (build.attributes.buildAudienceType !== 'APP_STORE_ELIGIBLE') throw Error('App Store Connect did not mark this build as eligible for App Store submission.');
      const detail = await api.request(`/v1/builds/${build.id}/buildBetaDetail`);
      state = detail.data.attributes.internalBuildState;
      if (terminal.has(state)) throw Error(`Apple internal testing state: ${state}.`);
      if (ready.has(state)) {
        for (const { group } of matches) {
          const assigned = await api.list(`/v1/betaGroups/${group.id}/relationships/builds`);
          if (assigned.some(({ id }) => id === build.id)) {
            console.log(`Velora ${MARKETING_VERSION} (${BUILD_NUMBER}) is available to the requested tester. Eligible for App Store submission, Apple internal state: ${state}.`);
            return;
          }
        }
        if (!triedAssignment) {
          const individualGroup = matches.find(({ memberCount }) => memberCount === 1)?.group;
          if (!individualGroup) throw Error('The build is ready but the tester has no dedicated group for a targeted assignment.');
          await api.request(`/v1/betaGroups/${individualGroup.id}/relationships/builds`, { data: [{ type: 'builds', id: build.id }] });
          triedAssignment = true;
          console.log('Assigned this build to the requested tester’s existing dedicated internal group.');
        }
      }
    }
    if (state !== lastState) console.log(`Apple internal build status: ${state}`);
    lastState = state;
    await delay(20_000);
  }
  throw Error(`Timed out verifying tester access. Last observed state: ${lastState ?? 'unknown'}.`);
}

run().catch((error) => {
  console.error(error.message);
  process.exitCode = 1;
});
