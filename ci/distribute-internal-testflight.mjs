import { createHash, createPrivateKey, sign } from 'node:crypto';
import { setTimeout as delay } from 'node:timers/promises';

// Distribute an already-uploaded internal-only build to the existing
// internal tester group that contains the configured tester.
//
// Uploading a build does not by itself notify internal testers when the
// internal group does not have automatic distribution enabled. The build
// must also be added to the group. This script performs that assignment
// through the App Store Connect API and reports the build state, so an
// internal-only upload can be delivered without re-uploading the build.

const { ASC_KEY_P8, ASC_KEY_ID, ASC_ISSUER_ID, MARKETING_VERSION, BUILD_NUMBER, TESTER_SHA256 } = process.env;
const origin = 'https://api.appstoreconnect.apple.com';
const bundle = 'black.velora.app';
const deadline = Date.now() + 15 * 60_000;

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
  async function request(path, body, methodOverride) {
    const url = new URL(path, origin);
    if (url.origin !== origin) throw Error('Invalid App Store Connect pagination URL.');
    const method = methodOverride ?? (body ? 'POST' : 'GET');
    const headers = { Authorization: `Bearer ${token()}` };
    if (body) headers['Content-Type'] = 'application/json';
    const maxAttempts = method === 'GET' ? 4 : 1;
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
      const detail = await response.json().catch(() => undefined);
      const code = detail?.errors?.[0]?.code;
      const title = detail?.errors?.[0]?.title;
      if (attempt === maxAttempts || ![429, 500, 502, 503, 504].includes(response.status)) {
        throw Error(`${method} ${url.pathname} returned HTTP ${response.status}${code ? ` (${code})` : ''}${title ? `: ${title}` : ''}.`);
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

async function run() {
  if (!/^\d+\.\d+\.\d+$/.test(MARKETING_VERSION ?? '') || !/^[1-9][0-9]*$/.test(BUILD_NUMBER ?? '')
      || !/^[a-f0-9]{64}$/.test(TESTER_SHA256 ?? '')) {
    throw Error('Supply a Velora version, build number, and the existing tester identifier.');
  }
  const api = createClient(privateSigner());
  const [app] = await api.list('/v1/apps', { 'filter[bundleId]': bundle });
  if (app?.attributes?.bundleId !== bundle) throw Error('The Velora App Store Connect record was not found.');
  console.log('Verified the Velora App Store Connect record.');

  const internalGroups = (await api.list(`/v1/apps/${app.id}/betaGroups`))
    .filter((group) => group.attributes.isInternalGroup === true);
  console.log(`Internal groups: ${internalGroups.map((g) =>
    `${g.attributes.name} (hasAccessToAllBuilds=${g.attributes.hasAccessToAllBuilds})`).join(', ') || 'none'}.`);

  const matches = [];
  for (const group of internalGroups) {
    const members = await api.list(`/v1/betaGroups/${group.id}/betaTesters`, { 'fields[betaTesters]': 'email,state' });
    const belongs = members.some(({ attributes }) => typeof attributes.email === 'string'
      && createHash('sha256').update(attributes.email.trim().toLowerCase()).digest('hex') === TESTER_SHA256);
    console.log(`Group ${group.attributes.name}: ${members.length} tester(s), configured tester ${belongs ? 'is' : 'is not'} a member.`);
    if (belongs) matches.push({ group, memberCount: members.length });
  }
  if (!matches.length) {
    throw Error('The configured tester does not belong to any existing Velora internal testing group, so this build cannot be pushed to that account.');
  }

  const ready = new Set(['READY_FOR_BETA_TESTING', 'IN_BETA_TESTING']);
  const terminal = new Set(['EXPIRED', 'MISSING_EXPORT_COMPLIANCE', 'PROCESSING_EXCEPTION']);
  let lastState;
  let triedAssignment = false;

  while (Date.now() < deadline) {
    const versions = await api.list(`/v1/apps/${app.id}/preReleaseVersions`);
    const train = versions.find(({ attributes }) => attributes.version === MARKETING_VERSION && attributes.platform === 'IOS');
    let state = 'WAITING_FOR_UPLOAD';
    if (train) {
      const builds = await api.list(`/v1/preReleaseVersions/${train.id}/builds`);
      const build = builds.find(({ attributes }) => attributes.version === BUILD_NUMBER);
      if (build) {
        state = build.attributes.processingState ?? 'UNKNOWN';
        console.log(`Build ${MARKETING_VERSION} (${BUILD_NUMBER}): processingState=${state}, `
          + `buildAudienceType=${build.attributes.buildAudienceType}, expired=${build.attributes.expired}, `
          + `usesNonExemptEncryption=${build.attributes.usesNonExemptEncryption}.`);
        if (build.attributes.expired || ['FAILED', 'INVALID'].includes(state)) {
          throw Error(`Apple build state: ${state}.`);
        }
        if (state === 'VALID') {
          if (build.attributes.buildAudienceType !== 'INTERNAL_ONLY') {
            throw Error(`Expected an INTERNAL_ONLY build, got ${build.attributes.buildAudienceType}.`);
          }
          const detail = await api.request(`/v1/builds/${build.id}/buildBetaDetail`);
          const internalState = detail.data.attributes.internalBuildState;
          console.log(`Internal build state: ${internalState}, autoNotifyEnabled=${detail.data.attributes.autoNotifyEnabled}.`);
          if (terminal.has(internalState)) throw Error(`Apple internal testing state: ${internalState}.`);
          if (ready.has(internalState)) {
            for (const { group } of matches) {
              const assigned = await api.list(`/v1/betaGroups/${group.id}/relationships/builds`);
              if (assigned.some(({ id }) => id === build.id)) {
                console.log(`Velora ${MARKETING_VERSION} (${BUILD_NUMBER}) is already assigned to internal group `
                  + `${group.attributes.name} and available to the configured tester.`);
                return;
              }
            }
            if (!triedAssignment) {
              const target = matches.find(({ memberCount }) => memberCount === 1)?.group ?? matches[0].group;
              await api.request(`/v1/betaGroups/${target.id}/relationships/builds`,
                { data: [{ type: 'builds', id: build.id }] });
              triedAssignment = true;
              console.log(`Assigned Velora ${MARKETING_VERSION} (${BUILD_NUMBER}) to internal group ${target.attributes.name}.`);
              // Confirm the assignment stuck before reporting success.
              const assigned = await api.list(`/v1/betaGroups/${target.id}/relationships/builds`);
              if (assigned.some(({ id }) => id === build.id)) {
                console.log('Assignment confirmed. TestFlight should now notify the internal tester.');
                return;
              }
              console.log('Assignment not visible yet, rechecking.');
            }
          }
          state = internalState;
        }
      }
    }
    if (state !== lastState) console.log(`Waiting for Apple processing. Current state: ${state}`);
    lastState = state;
    await delay(20_000);
  }
  throw Error(`Timed out distributing the internal build. Last observed state: ${lastState ?? 'unknown'}.`);
}

run().catch((error) => {
  console.error(error.message);
  process.exitCode = 1;
});
