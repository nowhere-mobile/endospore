// The generator of sealed-heads-v1.json: fixed vectors for the sealed vault and the raw-head envelope of
// docs/rotating-head-names-design.md section 12.
//
//   node gen-sealed-heads.mjs                 prints the JSON
//   node gen-sealed-heads.mjs --check <file>  exits 1 when the file differs from it by one byte
//
// It is written from that section and shares no code with either codec (this repository's agent, nowhere-cloud's
// browser modules), so a mistake in a codec cannot repeat itself here. Do not "fix" a vector by copying what a
// codec writes: when the two disagree, section 12 decides. It needs node and nothing else.
//
// EVERYTHING HERE IS INVENTED. No name, key, code or label belongs to a person or a device. Every input is a
// constant or a SHA-256 of a label below, so two runs give the same bytes. Fixed nonces are right for test vectors
// only: a writer draws a new random nonce for every box.
import { createCipheriv, createHash, createHmac, createPrivateKey, createPublicKey, hkdfSync } from 'node:crypto';
import { readFileSync } from 'node:fs';

// ---- primitives (section 12, "Notation") ----

const utf8 = (s) => Buffer.from(s, 'utf8');
const unhex = (s) => Buffer.from(s, 'hex');
const hex = (b) => b.toString('hex');
const b64 = (b) => b.toString('base64');
const bytesOf = (x) => (Buffer.isBuffer(x) ? x : utf8(x));
const sha256 = (b) => createHash('sha256').update(b).digest();
const HMAC = (key, msg) => createHmac('sha256', key).update(msg).digest();

const invented = (label) => sha256(utf8(`sealed-heads-v1/${label}`));

// box = nonce || ciphertext || tag. ad is empty for every box of section 12; only port_root's inner envelopes have it.
function BOX(key, nonce, plain, ad = Buffer.alloc(0)) {
  if (key.length !== 32 || nonce.length !== 12) throw new Error('BOX: bad key or nonce size');
  const c = createCipheriv('aes-256-gcm', key, nonce);
  c.setAAD(ad);
  return Buffer.concat([nonce, c.update(plain), c.final(), c.getAuthTag()]);
}

// One nonce per box, named after it. A name used twice is a mistake here, so it stops the run.
const usedNonces = new Set();
function newNonce(label) {
  const n = invented(`nonce/${label}`).subarray(0, 12);
  if (usedNonces.has(hex(n))) throw new Error(`nonce used twice: ${label}`);
  usedNonces.add(hex(n));
  return n;
}

// Spaces at the end. A length that is already a multiple gets none.
function padToMultiple(buf, size) {
  return Buffer.concat([buf, Buffer.alloc((size - (buf.length % size)) % size, 0x20)]);
}
function padToExactly(buf, size) {
  if (buf.length > size) throw new Error(`does not fit in ${size} bytes`);
  return Buffer.concat([buf, Buffer.alloc(size - buf.length, 0x20)]);
}

// JSON text of exactly this many levels, lists and objects in turn. The outermost bracket is level 1 of it.
function nested(levels) {
  let text = '';
  for (let i = levels; i > 0; i--) text = i % 2 ? `[${text}]` : `{${text ? `"x":${text}` : ''}}`;
  return text;
}

// The bytes of a text with one byte 0xff, which UTF-8 never has, in the place of <FF>.
function withByteFF(text) {
  const parts = text.split('<FF>');
  if (parts.length !== 2) throw new Error('withByteFF: not there exactly once');
  return Buffer.concat([utf8(parts[0]), Buffer.from([0xff]), utf8(parts[1])]);
}

// ---- constants ----

const C = {
  name: 'goldenprofile',
  pass: 'goldenpass',
  entropy: '00070e151c232a31383f464d545b6269',
  // nowhere-cloud cmd/exportwasm/recovery_test.go calls this value goldDK, but it is deriveKey(name, pass): the K of
  // section 12, never the vault's data key. The two Argon2id results are given because node may have no Argon2.
  k: '5994f95be6056672ffdd9609c2c418177b3696e78ea8173a79b6bcad90ae477f',
  rec_kek: 'ffc649227152b646e4ac64a086d52362cbec9ef7ab1b3dbca73a4cf3f0b97454',
  // Not derived from the passphrase: fixed stand-ins, so an opener must be handed the key itself.
  k_scope_de: hex(invented('k/#de')),
  k_scope_media: hex(invented('k/#media')),
  // The K of the new passphrase that a recovery sets.
  k_recovered: hex(invented('k/recovered')),
  se_kek: hex(invented('se-kek')),
  fido2_kek: hex(invented('fido2-kek')),
  // Portable key root: the root, and the hmac-secret output of the one security key.
  port_root_secret: hex(invented('port-root')),
  port_root_hmac: hex(invented('port-root-hmac')),
  tel_priv: hex(invented('tel-priv')),
  dk_scope_media: hex(invented('dk/#media')),
  dk_scope_wallet: hex(invented('dk/#wallet')),
};
const K = unhex(C.k);
const REC_KEK = unhex(C.rec_kek);
const REC_SEED = HMAC(REC_KEK, utf8('nowhere-recovery-seed-v1'));
const RECOVERY_REF = hex(sha256(utf8(`nowhere-recovery-ref:${C.name}\0${C.entropy}`)));

// X25519 from the raw private key: node takes it only inside a PKCS#8 wrapper.
function x25519Public(rawPrivate) {
  const der = Buffer.concat([unhex('302e020100300506032b656e04220420'), rawPrivate]);
  const pub = createPublicKey(createPrivateKey({ key: der, format: 'der', type: 'pkcs8' }));
  return pub.export({ format: 'der', type: 'spki' }).subarray(-32);
}
const TEL_PUB = b64(x25519Public(unhex(C.tel_priv)));

const manifestOf = (label) => hex(invented(`manifest/${label}`));

// ---- the values inside the slots and the header that are sealed on their own today ----
//
// The sealed format carries them as they are. inner lists how each one opens, for a test that wants to go that far.

class Inner {
  constructor(vaultName) {
    this.vault = vaultName;
    this.list = [];
  }

  // Like today's wrap: a random nonce in life, a fixed one here.
  wrap(where, key, plain, ad) {
    return this.#box(where, key, newNonce(`${this.vault}/inner/${where}`), plain, ad);
  }

  // Like today's seal: the nonce comes from the plaintext, so the same value always gives the same bytes.
  convergent(where, key, plain) {
    return this.#box(where, key, HMAC(key, plain).subarray(0, 12), plain);
  }

  #box(where, key, nonce, plain, ad) {
    const e = { where, key: hex(key), nonce: hex(nonce), plain: hex(plain) };
    if (ad) e.ad = hex(ad);
    this.list.push(e);
    return b64(BOX(key, nonce, plain, ad));
  }
}

const passSlot = (inn, i, dk, k = K) => ({ by: 'k', kind: 'pass', wrapped: inn.wrap(`slots[${i}].wrapped`, k, dk) });
const recoverySlot = (inn, i, dk, by = 'r') => (
  { by, kind: 'recovery', wrapped: inn.wrap(`slots[${i}].wrapped`, REC_KEK, dk) });
const seSlot = (inn, i, dk) => ({
  by: 'k',
  kind: 'se',
  wrapped: inn.wrap(`slots[${i}].wrapped`, unhex(C.se_kek), dk),
  label_sealed: inn.convergent(`slots[${i}].label_sealed`, dk, utf8('Invented test phone')),
});

// 240 bytes of credential id take the inner JSON past 512 bytes, so this slot has two blocks. The label is not
// ASCII, so a padding counted in characters instead of bytes gives a wrong length.
const LONG_CRED = b64(Buffer.concat(
  Array.from({ length: 8 }, (_, i) => invented(`fido2-cred/${i}`))).subarray(0, 240));
const fido2Slot = (inn, i, dk) => ({
  by: 'k',
  kind: 'fido2',
  wrapped: inn.wrap(`slots[${i}].wrapped`, unhex(C.fido2_kek), dk),
  cred_id: LONG_CRED,
  salt: b64(invented('fido2-salt')),
  uv: true,
  added: 1790000100,
  label: 'Clé bleue',
  transport: 'usb',
});
const ESCAPE_LABEL = 'Desk & <spare> key';

function telFields(inn, dk) {
  return { tel_pub: TEL_PUB, tel_priv: inn.wrap('header.tel_priv', dk, unhex(C.tel_priv)) };
}

// The scope index: a map of scope to {ref, wrapped, prev}. wrapped holds the scope's key; prev, when it is there, the
// key that a re-key in flight replaces. keys gives [scope, key, previous key or null].
function scopeIndexOf(inn, dk, keys) {
  const kek = HMAC(dk, utf8('nowhere-scope-index-v1'));
  const map = {};
  for (const [s, key, prev] of keys) {
    map[s] = {
      ref: hex(invented(`scope-ref/${s}`)),
      wrapped: inn.wrap(`header.scopes.${s}.wrapped`, kek, key),
      ...(prev ? { prev: inn.wrap(`header.scopes.${s}.prev`, kek, prev) } : {}),
    };
  }
  return inn.wrap('header.scopes', kek, utf8(JSON.stringify(map)));
}
const scopeIndex = (inn, dk, suffixes) => scopeIndexOf(inn, dk,
  suffixes.map((s) => [s, invented(`scope-key/${s}`), invented(`scope-prev/${s}`)]));

const PORT_GEN = 1;
function portRootAD(recoveryRef, gen) {
  const g = Buffer.alloc(8);
  g.writeBigUInt64BE(BigInt(gen));
  return Buffer.concat([utf8('nowhere-portroot'), Buffer.from([1]), utf8(recoveryRef), g]);
}
const hkdf32 = (ikm, info) => Buffer.from(hkdfSync('sha256', ikm, Buffer.alloc(0), utf8(info), 32));

function portRootDKOnly(inn, dk) {
  const key = hkdf32(dk, 'nowhere-portroot-dk-v1');
  const ad = portRootAD(RECOVERY_REF, PORT_GEN);
  return { v: 1, gen: PORT_GEN, on: true, dk: inn.wrap('header.port_root.dk', key, unhex(C.port_root_secret), ad) };
}
function portRootOneKey(inn, dk) {
  const key = hkdf32(Buffer.concat([dk, unhex(C.port_root_hmac)]), 'nowhere-portroot-fido2-v1');
  const ad = portRootAD(RECOVERY_REF, PORT_GEN);
  return {
    v: 1,
    gen: PORT_GEN,
    on: true,
    keys: [{
      cred_id: b64(Buffer.concat([invented('port-cred/0'), invented('port-cred/1')])),
      salt: b64(invented('port-salt')),
      uv: true,
      added: 1790000200,
      label: 'Desk key',
      transport: 'nfc',
      wrapped: inn.wrap('header.port_root.keys[0].wrapped', key, unhex(C.port_root_secret), ad),
    }],
  };
}

// ---- the sealed vault (12.1) ----

const MAGIC_VAULT = 'DSPRVLT1';

// body is the JSON text (or its bytes) up to and including `,"sig":"`. The MAC is over the blob with an empty sig value.
function sign(dk, body) {
  const start = Buffer.concat([utf8(MAGIC_VAULT), bytesOf(body)]);
  const end = utf8('"}');
  const headSigKey = HMAC(dk, utf8('nowhere-head-sig'));
  return Buffer.concat([start, utf8(b64(HMAC(headSigKey, Buffer.concat([start, end])))), end]);
}

// fields is an ordered list of [key, value]; sig always follows them.
const bodyOf = (fields) => `{${fields.map(([k, v]) => `${JSON.stringify(k)}:${JSON.stringify(v)}`).join(',')},"sig":"`;

// JSON.stringify leaves & < > as they are. Go's encoding/json writes them as below by default. Both are the same JSON.
const htmlEscaped = (s) => s.replace(/[&<>]/g, (c) => `\\u${c.charCodeAt(0).toString(16).padStart(4, '0')}`);

// clearText is the exact text of a clear recovery slot that another writer made. It must hold the values of that slot.
function makeVault({ name, note, k = K, slots, header, inner, dk, extra = [], escape = null, clearText = null }) {
  if (slots.some((s, i) => s.kind === 'recovery' && i !== slots.length - 1)) {
    throw new Error(`${name}: the recovery slot is not last`);
  }
  const jsonOf = (v) => (escape === 'html' ? htmlEscaped(JSON.stringify(v)) : JSON.stringify(v));
  const recSeed = header.rec_seed ? Buffer.from(header.rec_seed, 'base64') : null;
  const nonces = [];
  const seal = (label, key, plain) => {
    const n = newNonce(`${name}/${label}`);
    nonces.push(hex(n));
    return b64(BOX(key, n, plain));
  };

  const slotKey = { k: HMAC(k, utf8('nowhere-slot-outer-v1')) };
  if (recSeed) slotKey.r = HMAC(recSeed, utf8('nowhere-slot-outer-v1'));
  const slotsV3 = slots.map(({ by, ...slot }, i) => {
    const own = by === 'clear' && clearText !== null;
    if (own && JSON.stringify(JSON.parse(clearText)) !== JSON.stringify(slot)) throw new Error(`${name}: clearText is another slot`);
    if (own && clearText === JSON.stringify(slot)) throw new Error(`${name}: clearText is spelled as this generator does`);
    const plain = padToMultiple(utf8(own ? clearText : jsonOf(slot)), 512);
    return { by, box: by === 'clear' ? b64(plain) : seal(`slot${i}`, slotKey[by], plain) };
  });

  const kBoxPlain = { tel_pub: header.tel_pub ?? '', hardened: header.hardened ?? false };
  const kBox = seal('k_box', HMAC(k, utf8('nowhere-vault-kbox-v1')), padToExactly(utf8(JSON.stringify(kBoxPlain)), 256));

  const headerPlain = padToMultiple(utf8(jsonOf(header)), 4096);
  const headerBox = seal('header', HMAC(dk, utf8('nowhere-vault-header-v1')), headerPlain);

  const known = [['v', 2], ['slots_v3', slotsV3], ['k_box', kBox], ['header', headerBox]];
  const fields = [...known, ...extra];
  const blob = sign(dk, bodyOf(fields));
  return {
    fields,
    blob,
    dk,
    headerBlocks: headerPlain.length / 4096,
    json: {
      name,
      note,
      blob: b64(blob),
      dk: hex(dk),
      k: hex(k),
      rec_kek: slots.some((s) => s.kind === 'recovery') ? C.rec_kek : null,
      rec_seed: recSeed ? hex(recSeed) : null,
      nonces,
      slots,
      header,
      header_bytes: headerPlain.length,
      k_box: kBoxPlain,
      ...(escape ? { escape } : {}),
      ...(extra.length ? { outside: Object.fromEntries(extra) } : {}),
      ...(clearText !== null ? { clear_text: clearText } : {}),
      ...(extra.length || clearText !== null ? { resealed: b64(sign(dk, bodyOf(known))) } : {}),
      inner: inner.list,
    },
  };
}

const vaultDK = (name) => invented(`dk/${name}`);
const vaults = {};
function vault(name, note, build) {
  const dk = vaultDK(name);
  const inner = new Inner(name);
  const v = makeVault({ name, note, dk, inner, ...build(inner, dk) });
  vaults[name] = v;
  return v;
}

const common = (name, version) => ({
  manifest: manifestOf(name),
  recovery_ref: RECOVERY_REF,
  version,
  last_seal: 1790000000 + version,
});
const seeded = { rec_seed: b64(REC_SEED) };

vault('untied', 'pass and recovery slots, rec_seed, and every separately sealed field', (inn, dk) => ({
  slots: [passSlot(inn, 0, dk), recoverySlot(inn, 1, dk)],
  header: {
    ...common('untied', 7),
    history: [{ version: 6, manifest: manifestOf('untied/6'), time: 1789990000, kind: 'manual' },
      { version: 4, manifest: manifestOf('untied/4') }],
    head_kind: 'manual',
    release_gen: 3,
    pin: inn.convergent('header.pin', dk, utf8('2468')),
    ...telFields(inn, dk),
    scopes: scopeIndex(inn, dk, ['#de', '#media']),
    relay: inn.wrap('header.relay', dk, utf8('{"note":"invented relay record"}')),
    ...seeded,
  },
}));

vault('tied', 'a hardened profile: an se slot and a recovery slot, no pass slot', (inn, dk) => ({
  slots: [seSlot(inn, 0, dk), recoverySlot(inn, 1, dk)],
  header: { ...common('tied', 12), hardened: true, ...telFields(inn, dk), ...seeded },
}));

vault('fielded', 'a vault from before rec_seed: its recovery slot has no seal, and it draws no nonce', (inn, dk) => ({
  slots: [passSlot(inn, 0, dk), recoverySlot(inn, 1, dk, 'clear')],
  header: { ...common('fielded', 41), ...telFields(inn, dk) },
}));

vault('fido2', 'a security-key slot with all its metadata; the slot takes two blocks of 512', (inn, dk) => ({
  slots: [fido2Slot(inn, 0, dk), recoverySlot(inn, 1, dk)],
  header: { ...common('fido2', 3), ...telFields(inn, dk), ...seeded },
}));

vault('port_root_dk', 'port_root with the DK-only envelope', (inn, dk) => ({
  slots: [passSlot(inn, 0, dk), recoverySlot(inn, 1, dk)],
  header: { ...common('port_root_dk', 5), ...telFields(inn, dk), port_root: portRootDKOnly(inn, dk), ...seeded },
}));

vault('port_root_key', 'port_root with one security-key record and no DK-only envelope', (inn, dk) => ({
  slots: [passSlot(inn, 0, dk), recoverySlot(inn, 1, dk)],
  header: { ...common('port_root_key', 6), ...telFields(inn, dk), port_root: portRootOneKey(inn, dk), ...seeded },
}));

vault('scope_pass', 'the vault of goldenprofile#de: a pass slot under its own K, no recovery and no telephony', (inn, dk) => ({
  k: unhex(C.k_scope_de),
  slots: [passSlot(inn, 0, dk, unhex(C.k_scope_de))],
  header: { manifest: manifestOf('scope_pass'), version: 9, last_seal: 1790000009 },
}));

vault('rec_retire', 'after a code reissue that has not proved the old addresses empty, and after the cutover', (inn, dk) => ({
  slots: [passSlot(inn, 0, dk), recoverySlot(inn, 1, dk)],
  header: {
    ...common('rec_retire', 20),
    ...telFields(inn, dk),
    ...seeded,
    rec_retire: [
      { kind: 'seed', v: b64(invented('retired-seed')) },
      { kind: 'ref', v: hex(invented('retired-ref')) },
    ],
    v2_closed: true,
  },
}));

vault('long_history', '12 snapshots, a full scope index and a port_root record: the header takes two blocks of 4096', (inn, dk) => ({
  slots: [passSlot(inn, 0, dk), recoverySlot(inn, 1, dk)],
  header: {
    ...common('long_history', 113),
    history: Array.from({ length: 12 }, (_, i) => ({
      version: 112 - i,
      manifest: manifestOf(`long_history/${112 - i}`),
      time: 1789999000 - i * 3600,
      ...(i % 3 === 0 ? { kind: 'manual' } : {}),
    })),
    ...telFields(inn, dk),
    scopes: scopeIndex(inn, dk, ['#de', '#sys', '#keys', '#apps', '#ext', '#media', '#wallet']),
    port_root: portRootOneKey(inn, dk),
    ...seeded,
  },
}));

vault('unknown_keys', 'one key this version does not know inside the header and one outside it, both covered', (inn, dk) => ({
  slots: [passSlot(inn, 0, dk), recoverySlot(inn, 1, dk)],
  header: {
    ...common('unknown_keys', 8),
    ...telFields(inn, dk),
    ...seeded,
    x_later: { z: 1, a: [true, null, 'later'] },
  },
  extra: [['x_outside', { note: 'later' }]],
}));

vault('unknown_slot_key', 'one key this version does not know at the top level of a slot', (inn, dk) => ({
  slots: [{ ...passSlot(inn, 0, dk), x_slot_later: 'later' }, recoverySlot(inn, 1, dk)],
  header: { ...common('unknown_slot_key', 2), ...telFields(inn, dk), ...seeded },
}));

for (const [name, escape, how] of [
  ['label_plain', 'none', 'as the characters themselves'],
  ['label_escaped', 'html', 'as \\u0026, \\u003c and \\u003e']]) {
  vault(name, `a label with & < > in a slot and in port_root, written ${how}`, (inn, dk) => {
    const root = portRootOneKey(inn, dk);
    root.keys[0].label = ESCAPE_LABEL;
    return {
      escape,
      slots: [passSlot(inn, 0, dk), { ...fido2Slot(inn, 1, dk), label: ESCAPE_LABEL }, recoverySlot(inn, 2, dk)],
      header: { ...common(name, 15), ...telFields(inn, dk), port_root: root, ...seeded },
    };
  });
}

// A tie in flight: the index already has the scope's new key in wrapped, and the scope head is still under the old one.
vault('index_bare', 'a tied bare vault; its scope index has #media with wrapped and prev, and #de with wrapped only', (inn, dk) => ({
  slots: [seSlot(inn, 0, dk), recoverySlot(inn, 1, dk)],
  header: {
    ...common('index_bare', 30),
    hardened: true,
    ...telFields(inn, dk),
    scopes: scopeIndexOf(inn, dk, [
      ['#de', vaultDK('scope_pass'), null],
      ['#media', invented('scope-key/#media/next'), vaultDK('index_scope')],
    ]),
    ...seeded,
  },
}));

vault('index_scope', 'the vault of goldenprofile#media: only an se slot, so without the chip its DK comes from index_bare', (inn, dk) => ({
  k: unhex(C.k_scope_media),
  slots: [seSlot(inn, 0, dk)],
  header: { manifest: manifestOf('index_scope'), version: 11, last_seal: 1790000011, hardened: true },
}));

vault('levels_64', 'an unknown key takes the header and slot 0 to exactly 64 levels of nesting, their own object included', (inn, dk) => ({
  slots: [{ ...passSlot(inn, 0, dk), x_slot_later: JSON.parse(nested(63)) }, recoverySlot(inn, 1, dk)],
  header: { ...common('levels_64', 16), ...telFields(inn, dk), ...seeded, x_later: JSON.parse(nested(63)) },
}));

// Two clear recovery slots that another writer spelled in its own way. Every save keeps their bytes (point 6).
vault('clear_key_order', 'a clear recovery slot with wrapped before kind and white space between them; a save keeps those bytes', (inn, dk) => {
  const { by, kind, wrapped } = recoverySlot(inn, 1, dk, 'clear');
  return {
    slots: [passSlot(inn, 0, dk), { by, wrapped, kind }],
    header: { ...common('clear_key_order', 42), ...telFields(inn, dk) },
    clearText: `{"wrapped": "${wrapped}", "kind": "recovery"}`,
  };
});
vault('clear_unknown_key', 'a clear recovery slot with an unknown key that has white space in its value; a save keeps those bytes', (inn, dk) => {
  const slot = recoverySlot(inn, 1, dk, 'clear');
  return {
    slots: [passSlot(inn, 0, dk), { ...slot, x_slot_later: { z: 1, a: [true, 'later'] } }],
    header: { ...common('clear_unknown_key', 43), ...telFields(inn, dk) },
    clearText: `{"kind":"recovery","wrapped":"${slot.wrapped}","x_slot_later":{ "z" : 1, "a" : [ true, "later" ] }}`,
  };
});

if (vaults.untied.headerBlocks !== 1 || vaults.long_history.headerBlocks !== 2) {
  throw new Error('the header block counts are not what the notes say');
}

// ---- the DK of a scope vault from the bare vault's scope index (12.1 point 5) ----

const indexCases = [
  {
    name: 'only_prev_verifies',
    note: 'Both candidates unwrap. sig of the scope vault verifies under prev only, so prev is its DK.',
    bare: 'index_bare',
    scope: '#media',
    vault: 'index_scope',
    candidates: [
      { from: 'wrapped', key: hex(invented('scope-key/#media/next')), verifies: false },
      { from: 'prev', key: hex(vaultDK('index_scope')), verifies: true },
    ],
  },
  {
    name: 'wrapped_verifies',
    note: 'One candidate, and it is the DK.',
    bare: 'index_bare',
    scope: '#de',
    vault: 'scope_pass',
    candidates: [{ from: 'wrapped', key: hex(vaultDK('scope_pass')), verifies: true }],
  },
];

// The same for a scope whose head is an envelope (12.2 point 1): the envelope vector in_flight is sealed under prev.
indexCases.push({
  name: 'envelope_only_prev_opens',
  note: 'Both candidates unwrap. The envelope of the scope opens under prev only, so prev is its dk_scope. It is refused only when no candidate opens it.',
  bare: 'long_history',
  scope: '#ext',
  envelope: 'in_flight',
  candidates: [
    { from: 'wrapped', key: hex(invented('scope-key/#ext')), opens: false },
    { from: 'prev', key: hex(invented('scope-prev/#ext')), opens: true },
  ],
});

// ---- a recovery with the 12 words (12.1 point 6) ----
//
// It holds the recovery KEK and a new passphrase, and not the old K. It keeps no slot and needs none but the recovery
// slot to open. pin and hardened end with the old way in, as in today's recovery.

const recovers = Object.values(vaults).filter((v) => v.json.rec_kek).map((v) => {
  const base = v.json;
  const name = `recover/${base.name}`;
  const inner = new Inner(name);
  const { pin, hardened, rec_seed: _, rec_retire: retire, v2_closed: closed, x_later: later, ...rest } = base.header;
  const header = {
    ...rest,
    version: base.header.version + 1,
    ...seeded,
    ...(retire ? { rec_retire: retire } : {}),
    ...(closed ? { v2_closed: closed } : {}),
    ...(later ? { x_later: later } : {}),
  };
  const kNew = unhex(C.k_recovered);
  const result = makeVault({
    name, note: 'an example of what the recovery writes', k: kNew, dk: v.dk, inner, header,
    slots: [passSlot(inner, 0, v.dk, kNew), recoverySlot(inner, 1, v.dk)],
  });
  return {
    name: base.name,
    base: base.name,
    opens: base.slots.at(-1).by,
    keeps: [],
    header_drops: ['hardened', 'pin'].filter((k) => k in base.header),
    header_adds: base.header.rec_seed ? [] : ['rec_seed'],
    result: result.json,
  };
});

// ---- the raw-head envelope (12.2) ----

const scopeHash = (full) => hex(sha256(utf8(`nowhere-head-envelope-scope-v1\0${full}`)));

function envelopeBlob(dkScope, nonce, manifest, scope) {
  const blob = Buffer.concat([
    utf8('DSPRHED1'),
    BOX(HMAC(dkScope, utf8('nowhere-head-envelope-v1')), nonce, utf8(`{"manifest":"${manifest}","scope":"${scope}"}`)),
  ]);
  if (blob.length !== 190) throw new Error(`an envelope of ${blob.length} bytes`);
  return blob;
}

const envelopes = [
  ['media', '#media', C.dk_scope_media],
  ['wallet', '#wallet', C.dk_scope_wallet],
  // A re-key in flight: the scope index of the vault long_history has this key in prev.
  ['in_flight', '#ext', hex(invented('scope-prev/#ext'))],
].map(([name, suffix, dk]) => {
  const scopeName = C.name + suffix;
  const nonce = newNonce(`envelope/${name}`);
  const blob = envelopeBlob(unhex(dk), nonce, manifestOf(suffix), scopeHash(scopeName));
  return {
    name, blob: b64(blob), dk_scope: dk, scope_name: scopeName, scope: scopeHash(scopeName),
    manifest: manifestOf(suffix), nonce: hex(nonce), head_value: hex(sha256(blob)),
  };
});

// ---- refusals ----
//
// stop names the step at which a reader must stop, for a reader that holds K and for one that holds the recovery KEK.
// A null means that this reader reads the vault. sig_good says whether the blob's sig, as text, is right under its base's
// dk, so that a check cannot pass for a wrong reason.

const refusals = [];
const flipBit = (b64text, at) => {
  const b = Buffer.from(b64text, 'base64');
  b[at < 0 ? b.length + at : at] ^= 0x01;
  return b64(b);
};
const refuseVault = (name, base, blob, stopK, stopRec, sigGood, must, more = {}) => refusals.push({
  name, kind: 'vault', base, blob: b64(blob), stop: { k: stopK, rec: stopRec }, sig_good: sigGood, ...more, must,
});

{
  const U = vaults.untied;
  const sigOf = (blob) => blob.toString('utf8').slice(-46, -2);
  const oldSig = (fields) => utf8(`${MAGIC_VAULT}${bodyOf(fields)}${sigOf(U.blob)}"}`);
  const signed = (fields) => sign(U.dk, bodyOf(fields));
  const change = (key, f) => U.fields.map(([k, v]) => [k, k === key ? f(v) : v]);
  const without = (key) => U.fields.filter(([k]) => k !== key);
  // Byte 40 of a box is in its ciphertext: the nonce ends at 12.
  const headerFlipped = change('header', (h) => flipBit(h, 40));

  refuseVault('header_bit_flipped', 'untied', oldSig(headerFlipped), 'sig', 'sig', false,
    'A slot opens and gives the DK; sig is wrong. Stop there: the header is never tried.');
  refuseVault('slot_bit_flipped', 'untied',
    oldSig(change('slots_v3', (s) => s.map((e, i) => (i === 0 ? { ...e, box: flipBit(e.box, 40) } : e)))),
    'slot', 'sig', false,
    'Slot 0 (pass) is altered. With K no slot opens. With the recovery KEK slot 1 opens and sig is wrong.');
  refuseVault('sig_changed', 'untied',
    utf8(`${MAGIC_VAULT}${bodyOf(U.fields)}${flipBit(sigOf(U.blob), 0)}"}`), 'sig', 'sig', false,
    'Every box is good and only sig is altered. Stop at sig.');
  refuseVault('sig_missing', 'untied', utf8(`${MAGIC_VAULT}${bodyOf(U.fields).replace(/,"sig":"$/, '')}}`),
    'shape', 'shape', false,
    'There is no sig key, so the end is not the form of point 1. Stop before any key is used.');

  // Its slots open, with a DK that neither signed the blob nor sealed the header.
  const wrongDK = invented('dk/another-vault');
  const inner = new Inner('wrong_dk');
  const W = makeVault({
    name: 'wrong_dk', note: '', dk: U.dk, inner,
    slots: [passSlot(inner, 0, wrongDK), recoverySlot(inner, 1, wrongDK)], header: U.json.header,
  });
  refuseVault('wrong_dk', 'untied', W.blob, 'sig', 'sig', true,
    'Both slots open and give a DK that is not the one that signed. sig_good is about the base\'s dk; under the DK from the slot, sig is wrong. Stop at sig.');

  refuseVault('v1_with_slots_v3', 'untied', signed(change('v', () => 1)), 'shape', 'shape', true,
    'v is not 2 beside slots_v3. Stop before any key is used, and never read it as a vault of today\'s form.');
  const clearSlots = U.json.slots.map(({ by, ...slot }) => slot);
  refuseVault('clear_slots_beside', 'untied', signed([...U.fields, ['slots', clearSlots]]), 'shape', 'shape', true,
    'slots stands beside slots_v3, and its slots would open. Stop before any key is used.');
  refuseVault('clear_manifest_beside', 'untied', signed([...U.fields, ['manifest', U.json.header.manifest]]),
    'shape', 'shape', true,
    'manifest, a key of the header, stands outside it. Stop before any key is used, although the value equals the sealed one.');
  refuseVault('slots_v3_empty', 'untied', signed(change('slots_v3', () => [])), 'shape', 'shape', true,
    'slots_v3 is an empty list. Stop before any key is used; it is damage, not a wrong passphrase.');
  refuseVault('k_box_missing', 'untied', signed(without('k_box')), 'shape', 'shape', true,
    'k_box is absent. Stop before any key is used.');
  refuseVault('header_missing', 'untied', signed(without('header')), 'shape', 'shape', true,
    'header is absent. Stop before any key is used, and never go on with an empty header.');
  refuseVault('trailing_byte', 'untied', Buffer.concat([U.blob, utf8('\n')]), 'shape', 'shape', false,
    'One newline follows the closing brace. A JSON parser allows it; point 1 does not. Stop before any key is used.');
  refuseVault('header_damaged_sig_good', 'untied', signed(headerFlipped), 'header', 'header', true,
    'A slot opens, sig is good, and the header does not open. That is damage, never an empty header.');

  // The 44th character is padding, and the 43rd carries two bits that decode to nothing.
  const alphabet = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/';
  const canonical = sigOf(U.blob);
  const respelled = `${canonical.slice(0, 42)}${alphabet[alphabet.indexOf(canonical[42]) + 1]}=`;
  if (!Buffer.from(respelled, 'base64').equals(Buffer.from(canonical, 'base64'))) throw new Error('sig_other_spelling');
  refuseVault('sig_other_spelling', 'untied', utf8(`${MAGIC_VAULT}${bodyOf(U.fields)}${respelled}"}`), 'sig', 'sig', false,
    'sig decodes to the right 32 bytes, but its text is not the one canonical spelling. Stop at sig.');

  // A header that opens under the right key after a good sig, with other text in it.
  const headerText = JSON.stringify(U.json.header);
  const headerIs = (label, plain) => {
    const box = BOX(HMAC(U.dk, utf8('nowhere-vault-header-v1')), newNonce(`refusal/${label}`), padToMultiple(bytesOf(plain), 4096));
    return signed(change('header', () => b64(box)));
  };
  const refuseHeader = (name, plain, must) => refuseVault(name, 'untied', headerIs(name, plain), 'header', 'header', true,
    `sig is good and the header box opens. ${must} That is damage, never an empty header.`);
  const headerWith = (more) => JSON.stringify({ ...U.json.header, ...more });
  const once = (text, from, to) => {
    if (text.split(from).length !== 2) throw new Error(`not there exactly once: ${from}`);
    return text.replace(from, () => to);
  };
  refuseHeader('header_is_a_list', '[]', 'It is a list, not an object.');
  refuseHeader('header_is_null', 'null', 'It is null, not an object; some parsers read that as an object with no keys.');
  refuseHeader('header_is_two_objects', `${headerText}{}`, 'A second object follows the first.');
  refuseHeader('header_version_is_text', headerWith({ version: '7' }), 'version is a string, not a number.');
  refuseHeader('header_rec_seed_empty', headerWith({ rec_seed: '' }), 'rec_seed is there and empty, so it is not 32 bytes.');
  refuseHeader('header_rec_seed_31_bytes', headerWith({ rec_seed: b64(REC_SEED.subarray(0, 31)) }), 'rec_seed is 31 bytes.');
  const twice = `"manifest":"${U.json.header.manifest}",`;
  refuseHeader('header_key_twice', once(headerText, twice, twice + twice), 'manifest is there twice, with the same value.');
  refuseHeader('header_history_key_twice', once(headerText, '{"version":6,', '{"version":6,"version":6,'),
    'version is there twice in the first history entry, with the same value.');

  const withX = (text, value) => `${text.slice(0, -1)},"x":${value}}`;
  refuseHeader('header_65_levels', withX(headerText, nested(64)), 'An unknown key takes it to 65 levels of nesting, its own object included.');
  refuseHeader('header_not_utf8', withByteFF(withX(headerText, '"<FF>"')), 'The string of an unknown key holds the byte 0xff, so it is not UTF-8.');

  // JSON writes the line break inside the string as \n.
  const broken = (text) => `${text.slice(0, 76)}\n${text.slice(76)}`;
  refuseVault('header_box_line_break', 'untied', signed(change('header', broken)), 'header', 'header', true,
    'A line break stands inside the base64 of header. That is not the canonical spelling, so the header does not open, although sig is good.');

  // Slot 0 (pass) is bad under a good sig. The recovery slot is good, so its reader reads the vault.
  const refuseSlot = (name, blob, must) => refuseVault(name, 'untied', blob, 'slot', null, true,
    `${must} With K no slot gives a DK. With the recovery KEK the vault reads as its base, but slot 0 counts as one that does not open, so a save is refused.`,
    { shut: [0] });
  const slotIs = (label, plain) => signed(change('slots_v3', (s) => s.map((e, i) => (i !== 0 ? e : {
    ...e,
    box: b64(BOX(HMAC(K, utf8('nowhere-slot-outer-v1')), newNonce(`refusal/${label}`), padToMultiple(bytesOf(plain), 512))),
  }))));
  const { by: _, ...pass } = U.json.slots[0];
  const refuseSlotText = (name, plain, must) => refuseSlot(name, slotIs(name, plain), must);
  refuseSlotText('slot_kind_empty', JSON.stringify({ ...pass, kind: '' }), 'The box of slot 0 opens and its kind is empty; its wrapped is good.');
  refuseSlotText('slot_wrapped_empty', JSON.stringify({ ...pass, wrapped: '' }), 'The box of slot 0 opens and its wrapped is empty.');
  refuseSlotText('slot_key_twice', `{"kind":"pass","kind":"pass","wrapped":"${pass.wrapped}"}`,
    'The box of slot 0 opens and kind is there twice, with the same value.');
  refuseSlot('slot_box_line_break', signed(change('slots_v3', (s) => s.map((e, i) => (i === 0 ? { ...e, box: broken(e.box) } : e)))),
    'A line break stands inside the base64 of the box of slot 0.');
  refuseSlotText('slot_65_levels', withX(JSON.stringify(pass), nested(64)),
    'The box of slot 0 opens, and an unknown key takes its text to 65 levels of nesting, its own object included.');
  refuseSlotText('slot_not_utf8', withByteFF(withX(JSON.stringify(pass), '"<FF>"')),
    'The box of slot 0 opens, and the string of an unknown key holds the byte 0xff, so it is not UTF-8.');

  // Two about the recovery slot. Slot 0 is good, so a reader with K reads the vault, and the writer refuses to save it.
  const recBox = (label, seed, plain) => (
    { by: 'r', box: b64(BOX(HMAC(seed, utf8('nowhere-slot-outer-v1')), newNonce(`refusal/${label}`), padToMultiple(utf8(plain), 512))) });
  const { by: _by, ...rec } = U.json.slots[1];
  refuseVault('slot_r_other_rec_seed', 'untied',
    signed(change('slots_v3', (s) => [s[0], recBox('slot_r_other_rec_seed', invented('another-rec-seed'), JSON.stringify(rec))])), null, 'slot', true,
    'The recovery slot is sealed under another rec_seed than the one in the header, and its inner text is good. With K the vault reads as its base, but slot 1 counts as one that does not open, so a save is refused. With the recovery KEK no slot opens.',
    { shut: [1] });
  const second = { kind: 'recovery', wrapped: b64(BOX(REC_KEK, newNonce('refusal/second_recovery_slot/inner'), U.dk)) };
  refuseVault('second_recovery_slot', 'untied',
    signed(change('slots_v3', (s) => [...s, recBox('second_recovery_slot', REC_SEED, JSON.stringify(second))])), null, null, true,
    'A second recovery slot, sealed under the right rec_seed, with the same DK. Every slot opens and the vault reads as its base with one slot more; a writer that is given its slots refuses.',
    { shut: [], write: 'refused' });
}

{
  const [M, W] = envelopes;
  const refuseEnvelope = (name, blob, stop, must, scopeName = M.scope_name) => refusals.push({
    name, kind: 'envelope', base: 'media', scope_name: scopeName, blob: b64(blob), stop: { dk_scope: stop }, must,
  });
  const mkText = (label, plain) => Buffer.concat([
    utf8('DSPRHED1'), BOX(HMAC(unhex(M.dk_scope), utf8('nowhere-head-envelope-v1')), newNonce(`envelope/${label}`), utf8(plain))]);
  const mk = (label, manifest, scope) => envelopeBlob(unhex(M.dk_scope), newNonce(`envelope/${label}`), manifest, scope);
  refuseEnvelope('envelope_other_scope', mk('other_scope', M.manifest, W.scope), 'scope',
    'It opens under the dk_scope of its base, and names goldenprofile#wallet. A reader of goldenprofile#media stops at the scope check.');
  refuseEnvelope('envelope_upper_case_manifest', mk('upper_case', M.manifest.toUpperCase(), M.scope), 'manifest',
    'It opens and names the right scope; its manifest is in upper case. Stop there, and never lower it.');
  const altered = Buffer.from(M.blob, 'base64');
  altered[60] ^= 0x01;
  refuseEnvelope('envelope_altered', altered, 'open',
    'One bit of the ciphertext is flipped, so it does not open. That is damage, never an absent scope.');
  refuseEnvelope('envelope_extra_key', mkText('extra_key', `{"manifest":"${M.manifest}","scope":"${M.scope}","x":1}`), 'open',
    'The box opens, and its JSON has a third key. It is not the form of point 2, so it counts as one that does not open.');
  refuseEnvelope('envelope_key_order', mkText('key_order', `{"scope":"${M.scope}","manifest":"${M.manifest}"}`), 'open',
    'The box opens, and scope stands before manifest. It has the right size and the right values, and it counts as one that does not open.');
  // The JSON is compared byte for byte, not parsed: the fixed parts must stand at their places in a text of 154 bytes.
  // So another length is another form, and a backslash or a quote among the 64 characters is a wrong character of the value.
  const mkValues = (label, manifest, scope) => mkText(label, `{"manifest":"${manifest}","scope":"${scope}"}`);
  refuseEnvelope('envelope_manifest_63', mkValues('manifest_63', M.manifest.slice(0, 63), M.scope), 'open',
    'manifest has 63 characters and scope is right. The text is 153 bytes, not the form of point 2, so it counts as one that does not open.');
  refuseEnvelope('envelope_scope_63', mkValues('scope_63', M.manifest, M.scope.slice(0, 63)), 'open',
    'scope has 63 characters. The text is 153 bytes, not the form of point 2, so it counts as one that does not open.');
  refuseEnvelope('envelope_manifest_65_scope_63', mkValues('manifest_65_scope_63', `${M.manifest}0`, M.scope.slice(0, 63)), 'open',
    'manifest has 65 characters and scope 63, so the text has the right 154 bytes, but its fixed parts are not at their places. It counts as one that does not open.');
  for (const [name, char] of [['backslash', '\\'], ['quote', '"']]) {
    const spoil = (value) => `${value.slice(0, 20)}${char}${value.slice(21)}`;
    refuseEnvelope(`envelope_manifest_with_${name}`, mkValues(`manifest_with_${name}`, spoil(M.manifest), M.scope), 'manifest',
      `Character 21 of the 64 of manifest is a raw ${name}. The text has the form of point 2 and the scope is right, so the manifest check refuses it; the text is no JSON, and nothing parses it.`);
    refuseEnvelope(`envelope_scope_with_${name}`, mkValues(`scope_with_${name}`, M.manifest, spoil(M.scope)), 'scope',
      `Character 21 of the 64 of scope is a raw ${name}. The text has the form of point 2, so the scope check refuses it; the text is no JSON, and nothing parses it.`);
  }
  refuseEnvelope('envelope_at_a_bare_name', mk('bare_name', M.manifest, scopeHash(C.name)), 'scope',
    'It is read at the bare head of goldenprofile, and its scope is the hash of that very name. A bare head never holds an envelope.', C.name);
}

// ---- keys of a wrong length ("Notation") ----
//
// given is handed to a reader as the key that key names. It is not 32 bytes, so the reader refuses it before it computes
// anything. would_give is the manifest that a reader without that check returns. Anybody has the empty key. HMAC fills a
// short key with zero bytes, so a 32-byte key with one zero byte more computes the same as without it.

const wrongKeys = [];
{
  const U = vaults.untied;
  const [M] = envelopes;
  const none = Buffer.alloc(0);
  const longer = (key) => Buffer.concat([key, Buffer.alloc(1)]);
  const row = (name, kind, base, blob, key, given, wouldGive, note, more = {}) => wrongKeys.push({
    name, kind, base, ...more, blob: b64(blob), key, given: hex(given), would_give: wouldGive, note });
  const forged = manifestOf('forged');

  const plain = padToMultiple(utf8(JSON.stringify({ ...U.json.header, manifest: forged })), 4096);
  const box = b64(BOX(HMAC(none, utf8('nowhere-vault-header-v1')), newNonce('wrong_key/empty_dk'), plain));
  row('empty_dk', 'vault', 'untied', sign(none, bodyOf(U.fields.map(([k, v]) => [k, k === 'header' ? box : v]))), 'dk', none, forged,
    'header and sig are made under an empty DK, and the rest is copied from the base. Its sig verifies under the key given. Under the DK that a slot gives, sig is wrong.');
  row('dk_33_bytes', 'vault', 'untied', U.blob, 'dk', longer(U.dk), U.json.header.manifest,
    'The blob is the base itself; the key given is its DK with one zero byte more.');

  const envNonce = newNonce('wrong_key/empty_dk_scope');
  row('empty_dk_scope', 'envelope', 'media', envelopeBlob(none, envNonce, forged, M.scope), 'dk_scope', none, forged,
    'An envelope sealed under an empty dk_scope, with the right scope. It has no sig, so nothing after the open would refuse it.',
    { scope_name: M.scope_name });
  row('dk_scope_33_bytes', 'envelope', 'media', Buffer.from(M.blob, 'base64'), 'dk_scope', longer(unhex(M.dk_scope)), M.manifest,
    'The blob is the base itself; the key given is its dk_scope with one zero byte more.', { scope_name: M.scope_name });
}

// ---- what a blob that begins with DSPRVLT1 is (12.1 point 5) ----
//
// class is old, sealed or damaged. Every changed blob is signed again wherever it still has the form for it, so its class
// comes from its shape and never from a bad sig. No key is needed to answer.

const classify = [];
{
  const U = vaults.untied;
  const blobOf = (json) => Buffer.concat([utf8(MAGIC_VAULT), bytesOf(json)]);
  const jsonText = (blob) => blob.toString('utf8').slice(MAGIC_VAULT.length);
  const row = (name, cls, blob, note, more = {}) => classify.push({ name, class: cls, blob: b64(blob), ...more, note });
  const signed = (fields) => sign(U.dk, bodyOf(fields));
  const value = Object.fromEntries(U.fields);
  const rename = (from, to) => U.fields.map(([k, v]) => [k === from ? to : k, v]);
  const without = (key) => U.fields.filter(([k]) => k !== key);
  // Fields as JSON text, for a key given twice or spelled with an escape.
  const signedText = (body) => sign(U.dk, `{${body},"sig":"`);
  const member = (key) => `${JSON.stringify(key)}:${JSON.stringify(value[key])}`;
  const goodBody = U.fields.map(([k]) => member(k)).join(',');

  // Today's form. Its sig stands in the middle and is over the known fields, with an empty sig.
  const oldDK = vaultDK('old');
  const oldInner = new Inner('old');
  const noBy = ({ by, ...slot }) => slot;
  const oldSlots = [passSlot(oldInner, 0, oldDK), recoverySlot(oldInner, 1, oldDK)].map(noBy);
  const oldVault = ({ v = 1, slots = oldSlots, pin, more = {} } = {}) => {
    const text = (sig, extra) => JSON.stringify({
      ...(v === null ? {} : { v }), slots, manifest: manifestOf('old'), recovery_ref: RECOVERY_REF, version: 4,
      last_seal: 1790000004, sig, pin, tel_pub: TEL_PUB, ...extra,
    });
    const sig = b64(HMAC(HMAC(oldDK, utf8('nowhere-head-sig')), blobOf(text('', {}))));
    return text(sig, more);
  };
  const oldText = oldVault();
  // An unknown key with this raw JSON as its value, at the end of a JSON object.
  const withRaw = (json, raw) => `${json.slice(0, -1)},"x":${raw}}`;
  const slotsMember = `"slots":${JSON.stringify(oldSlots)}`;

  row('old', 'old', blobOf(oldText), 'A vault of today\'s form.');
  row('old_label_is_slots_v3', 'old', blobOf(oldVault({
    slots: [oldSlots[0], { ...noBy(fido2Slot(oldInner, 2, oldDK)), label: 'slots_v3' }, oldSlots[1]] })),
    'The label of a security-key slot is the text slots_v3. It is a value, not a key.');
  row('old_unknown_key', 'old', blobOf(oldVault({ more: { x_later: { slots_v3: 1 } } })),
    'A key that this version does not know, which holds an object with a key slots_v3. Only a key at the top level counts.');
  row('old_64_levels', 'old', blobOf(withRaw(oldText, nested(63))), 'An unknown key takes it to exactly 64 levels of nesting, the outermost object included.');
  row('old_dotless_i', 'old', blobOf(oldVault({ pin: 'today', more: { 'p\u0131n': 'later' } })),
    'Beside pin stands a key p, U+0131 (i without its dot), n. strings.EqualFold does not take it for pin, so it is an unknown key.');
  row('sealed', 'sealed', U.blob, 'The vector untied.', { reads_as: 'untied' });
  row('sealed_unknown_key', 'sealed', signed([...U.fields, ['x_outside', { slots: [1], manifest: 'later' }]]),
    'A key that this version does not know, which holds keys named slots and manifest. Only a key at the top level counts.',
    { reads_as: 'untied' });

  row('sealed_64_levels', 'sealed', signedText(`${goodBody},"x":${nested(63)}`),
    'An unknown key takes it to exactly 64 levels of nesting, the outermost object included.', { reads_as: 'untied' });
  row('sealed_dotless_i', 'sealed', signed([...U.fields, ['p\u0131n', 'later']]),
    'A key p, U+0131 (i without its dot), n. strings.EqualFold does not take it for pin, so it is an unknown key.', { reads_as: 'untied' });
  row('sealed_dotted_capital_i', 'sealed', signed([...U.fields, ['rec_ret\u0130re', 'later']]),
    'A key rec_ret, U+0130 (capital I with a dot), re. strings.EqualFold does not take it for rec_retire, so it is an unknown key.',
    { reads_as: 'untied' });

  // Nine blobs from a review: the first two codecs gave different answers for all but the last.
  row('cut_inside_a_key', 'damaged', blobOf('{"v":2,"slo'), 'A blob cut short.');
  row('cut_after_v', 'damaged', blobOf('{"v":2,'), 'A blob cut short.');
  row('v1_with_k_box_and_header', 'damaged', signed([['v', 1], ['k_box', value.k_box], ['header', value.header]]),
    'v is 1, and k_box and header are there.');
  row('header_alone', 'damaged', blobOf(`{${member('header')}}`), 'Only header.');
  row('upper_case_v_alone', 'damaged', blobOf('{"V":2}'), 'V is not v, and there are no slots.');
  row('unknown_key_twice_first', 'damaged', signedText(`"x":0,"x":0,${goodBody}`), 'An unknown key is there twice, before a good vault.');
  row('v_twice_old_slot_and_slots_v3', 'damaged', signedText(`"v":1,"v":1,"slots":[${JSON.stringify(oldSlots[0])}],${member('slots_v3')}`),
    'v is there twice, with a slot of today\'s form beside slots_v3.');
  row('old_slots_and_escaped_slots_v3', 'damaged',
    signedText(`"v":1,${slotsMember},"slots\\u005fv3":${JSON.stringify(value.slots_v3)},${member('k_box')}`),
    'slots of today\'s form, beside slots_v3 with its underscore written as an escape, and k_box.');
  row('not_json', 'damaged', blobOf('not json'), 'No JSON at all.');

  row('magic_alone', 'damaged', blobOf(''), 'Nothing follows the magic.');
  row('sealed_cut_last_byte', 'damaged', U.blob.subarray(0, -1), 'The closing brace of a good vault is missing.');
  row('old_cut_last_byte', 'damaged', blobOf(oldText.slice(0, -1)), 'The closing brace of a vault of today\'s form is missing.');
  row('sealed_trailing_text', 'damaged', Buffer.concat([U.blob, utf8('{}')]), 'A second object follows a good vault.');
  row('old_trailing_text', 'damaged', blobOf(`${oldText}{}`), 'A second object follows a vault of today\'s form.');
  row('a_list', 'damaged', blobOf(`[${oldText}]`), 'A list that holds a vault of today\'s form.');

  row('v2_without_slots_v3', 'damaged', signed(without('slots_v3')), 'v is 2 and slots_v3 is absent.');
  row('v2_with_old_slots', 'damaged', blobOf(oldVault({ v: 2 })), 'Today\'s form with v 2.');
  row('v3', 'damaged', signed(U.fields.map(([k, v]) => [k, k === 'v' ? 3 : v])), 'v is 3: a later form, which this reader cannot read.');
  row('old_pin_null', 'damaged', blobOf(oldVault({ more: { pin: null } })), 'pin, a key of today\'s form, holds null.');
  row('old_Manifest_and_MANIFEST', 'damaged',
    blobOf(oldText.replace('"manifest":', '"Manifest":"later","MANIFEST":')),
    'manifest stands there twice, both times in another letter case. Today\'s parser takes the last one.');
  row('old_slots_empty', 'damaged', blobOf(oldVault({ slots: [] })), 'slots is an empty list.');
  row('old_slots_absent', 'damaged', signed([['v', 1], ['manifest', manifestOf('old')]]), 'v is 1 and slots is absent.');
  row('old_with_k_box', 'damaged', blobOf(oldVault({ more: { k_box: value.k_box } })), 'Today\'s form with k_box.');
  row('old_with_header', 'damaged', blobOf(oldVault({ more: { header: value.header } })), 'Today\'s form with header.');

  row('sealed_v_twice', 'damaged', signedText(`"v":2,${goodBody}`), 'v is there twice, with the same value.');
  row('sealed_v_twice_by_escape', 'damaged', signedText(`"\\u0076":2,${goodBody}`), 'v is there twice, once written as an escape.');
  row('sealed_slots_v3_twice', 'damaged', signedText(`${goodBody},${member('slots_v3')}`), 'slots_v3 is there twice, with the same value.');
  row('sealed_box_twice_in_a_slot_entry', 'damaged',
    signedText(goodBody.replace(/"box":"[^"]*"/, (m) => `${m},${m}`)), 'box is there twice in the first entry of slots_v3, with the same value.');
  row('old_v_twice', 'damaged', blobOf(oldText.replace('{"v":1,', '{"v":1,"v":1,')), 'Today\'s form with v twice.');

  row('sealed_65_levels', 'damaged', signedText(`${goodBody},"x":${nested(64)}`),
    'An unknown key takes a good vault to 65 levels of nesting, the outermost object included.');
  row('old_65_levels', 'damaged', blobOf(withRaw(oldText, nested(64))),
    'An unknown key takes a vault of today\'s form to 65 levels of nesting, the outermost object included.');
  row('sealed_not_utf8', 'damaged', sign(U.dk, withByteFF(`{${goodBody},"x":"<FF>","sig":"`)),
    'The string of an unknown key beside a good vault holds the byte 0xff, so the text is not UTF-8.');
  row('old_not_utf8', 'damaged', blobOf(withByteFF(withRaw(oldText, '"<FF>"'))),
    'The string of an unknown key in a vault of today\'s form holds the byte 0xff, so the text is not UTF-8.');

  row('old_v_absent', 'damaged', blobOf(oldVault({ v: null })), 'Today\'s form without v.');
  row('old_v_0', 'damaged', blobOf(oldVault({ v: 0 })), 'Today\'s form with v 0.');
  for (const [key, val] of [
    ['V', 1], ['Slots', oldSlots], ['\u017flots', oldSlots], ['Manifest', manifestOf('old')], ['TEL_PUB', TEL_PUB], ['Sig', '']]) {
    row(`old_${key.replace('\u017f', 'long_s_')}_beside`, 'damaged', blobOf(oldVault({ more: { [key]: val } })),
      `Today's form, with ${key} beside the same key in lower case. Today's parser would take the last one.`);
  }

  for (const [key, val] of [['Slots', oldSlots], ['\u017flots', oldSlots], ['Manifest', manifestOf('untied')], ['REC_SEED', b64(REC_SEED)],
    ['head_\u212aind', 'manual']]) {
    const name = key.replace('\u017f', 'long_s_').replace('\u212a', 'kelvin_k_');
    row(`beside_${name}`, 'damaged', signed([...U.fields, [key, val]]),
      `${key} stands beside the boxes of a good vault: slots, or a key of the header, in another letter case.`);
  }
  for (const key of ['slots_v3', 'k_box', 'header']) {
    const other = key === 'header' ? 'Header' : key.toUpperCase();
    row(`${other}_instead`, 'damaged', signed(rename(key, other)), `${other} stands where ${key} belongs, so ${key} is absent.`);
  }
  for (const [key, val] of [['SLOTS_V3', []], ['Header', '']]) {
    row(`${key}_beside`, 'sealed', signed([...U.fields, [key, val]]),
      `${key} stands beside a good vault. It is neither slots nor a key of the header, so it is an unknown key and is ignored; it must not take the place of the right one.`,
      { reads_as: 'untied' });
  }
  row('old_Slots_instead', 'damaged', blobOf(oldText.replace('"slots":', '"Slots":')), 'Today\'s form with Slots where slots belongs.');
}

// ---- output ----

const about = [
  'Vectors for docs/rotating-head-names-design.md section 12 (nowhere-phone): the sealed vault and the raw-head envelope.',
  'Made by core/agent/testdata/gen-sealed-heads.mjs, which shares no code with a codec. Do not edit this file by hand.',
  'Everything in it is invented: no name, key or label belongs to a person or a device.',
  'Blobs are standard base64; keys, DKs, seeds and nonces are lower-case hex; a value inside header, slots or k_box is as the vault holds it.',
  'k is the Argon2id key of the name and the passphrase, except in scope_pass, whose k is an invented fixed 32-byte key, as are se_kek, fido2_kek and both dk_scope values.',
  'nonces are in the order the boxes are written: the slots in order, k_box, header. A clear slot has none.',
  'A sealed plaintext is the object as printed here, its keys in this order, with no white space, then the padding spaces. by is not in a slot\'s plaintext: it stands beside the box.',
  'header_bytes is the size of the padded header. outside lists the unknown keys outside it, and resealed is the blob that a writer makes from that vault with the same nonces: outside is gone, an unknown key of the header or of a slot stays, and a clear slot keeps its bytes.',
  'clear_text is the exact text of a clear recovery slot, before its padding, when another writer spelled it: its slot in slots gives the values only. resealed is then equal to blob.',
  'A level of nesting is one object or list, and the outermost object of a text is level 1: {\"x\":[]} has two.',
  'escape is there on the two vaults whose label holds & < >: none writes them as they are, html as \\u0026, \\u003c and \\u003e, in the slots and in the header. A reader reads both; a writer may use either.',
  'inner lists the boxes that slots and header already hold today, with the key, the nonce, the associated data (ad) and the plaintext of each, all in hex.',
  'A refusal is made from the vector its base names. The steps are, in order: for a vault shape (nothing is decrypted), slot (one slot opens and gives a DK), sig, header; for an envelope open, scope, manifest. stop names the step that must refuse, per key the reader holds; null means that this reader reads the vault as its base. shut lists the slots that count as not opened for a reader that holds every key, so a save of that vault is refused when shut is not empty. write is there, as refused, when a writer refuses the slots of that vault although all of them open. scope_name is the name at which an envelope is read.',
  'wrong_keys hands a reader a key that is not 32 bytes: key names which one (dk or dk_scope) and given is its hex, empty for a key of no bytes. The reader refuses it before it computes anything; would_give is the manifest that a reader without that check returns.',
  'classify gives the class (old, sealed or damaged) of a blob that begins with DSPRVLT1. reads_as names the vault whose values a sealed one gives. A vault refusal is damaged when its stop is shape, and sealed otherwise.',
  'index gives, for a scope vault, the candidates for its DK that the scope index of the vault bare holds, in the order they are tried, and which one verifies its sig. A row with envelope in the place of vault is the same for a scope whose head is that envelope, and opens says which candidate opens it.',
  'recover is a recovery with the 12 words and a new passphrase, whose K is k_recovered: opens is the by of the only slot it opens, keeps the slots it keeps (none), header_drops and header_adds the header keys that end or begin. result is an example of what it writes, in the form of a vault. A real recovery also moves the scopes, so its scopes value differs.',
].join(' ');

const text = `${JSON.stringify({
  about,
  constants: C,
  vaults: Object.values(vaults).map((v) => v.json),
  envelopes,
  refusals,
  wrong_keys: wrongKeys,
  classify,
  index: indexCases,
  recover: recovers,
}, null, 1)}\n`;

const args = process.argv.slice(2);
if (args.length === 0) {
  process.stdout.write(text);
} else if (args.length === 2 && args[0] === '--check') {
  if (!readFileSync(args[1]).equals(utf8(text))) {
    console.error(`${args[1]} is not what gen-sealed-heads.mjs prints`);
    process.exit(1);
  }
  console.log(`${args[1]} matches, sha256 ${hex(sha256(utf8(text)))}`);
} else {
  console.error('usage: node gen-sealed-heads.mjs [--check <file>]');
  process.exit(2);
}
