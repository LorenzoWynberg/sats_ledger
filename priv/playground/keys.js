// The wallet's keys, made and kept in the browser. The server never sees
// the 12 words or the private key: only the public key, and signatures.
//
//   12 words (BIP39)  --PBKDF2-->  seed  --HKDF-->  Ed25519 private key
//
// On a device, the words are sealed with a passkey: the passkey's PRF output
// (a secret only that passkey can produce) becomes an AES-GCM key that
// encrypts the words in localStorage. Unlocking asks for the passkey again.
//
// Only WebCrypto is used, no libraries, so this file runs in a browser and
// in Node (where it is checked against the BIP39 test vectors).

const enc = new TextEncoder();
const subtle = globalThis.crypto.subtle;

export const b64url = (bytes) =>
  btoa(String.fromCharCode(...new Uint8Array(bytes))).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");

export const unb64url = (s) =>
  Uint8Array.from(atob(s.replace(/-/g, "+").replace(/_/g, "/")), (c) => c.charCodeAt(0));

const hex = (bytes) => [...new Uint8Array(bytes)].map((b) => b.toString(16).padStart(2, "0")).join("");

// ---- 12 words (BIP39) -------------------------------------------------------

export async function loadWordlist(url = "/assets/bip39-english.txt") {
  const words = (await (await fetch(url)).text()).trim().split("\n");
  if (words.length !== 2048) throw new Error("wordlist must have 2048 words");
  return words;
}

// 128 random bits plus a 4-bit checksum, cut into 12 pieces of 11 bits:
// each piece picks one of the 2048 words.
export async function entropyToMnemonic(entropy, wordlist) {
  const hash = new Uint8Array(await subtle.digest("SHA-256", entropy));
  const bits = [...entropy].map((b) => b.toString(2).padStart(8, "0")).join("") +
    hash[0].toString(2).padStart(8, "0").slice(0, entropy.length / 4);
  return bits.match(/.{11}/g).map((chunk) => wordlist[parseInt(chunk, 2)]).join(" ");
}

export const generateMnemonic = (wordlist) =>
  entropyToMnemonic(globalThis.crypto.getRandomValues(new Uint8Array(16)), wordlist);

export const normalize = (mnemonic) => mnemonic.normalize("NFKD").trim().toLowerCase().split(/\s+/).join(" ");

// The words back to their entropy; null if a word is unknown or the checksum
// fails (a typo or a word in the wrong place).
export async function mnemonicToEntropy(mnemonic, wordlist) {
  const words = normalize(mnemonic).split(" ");
  if (words.length !== 12) return null;
  const indexes = words.map((w) => wordlist.indexOf(w));
  if (indexes.includes(-1)) return null;
  const bits = indexes.map((i) => i.toString(2).padStart(11, "0")).join("");
  const entropy = Uint8Array.from(bits.slice(0, 128).match(/.{8}/g), (b) => parseInt(b, 2));
  return (await entropyToMnemonic(entropy, wordlist)) === words.join(" ") ? entropy : null;
}

// The standard BIP39 seed: PBKDF2-HMAC-SHA512, 2048 rounds, salt "mnemonic".
export async function mnemonicToSeed(mnemonic, passphrase = "") {
  const key = await subtle.importKey("raw", enc.encode(normalize(mnemonic)), "PBKDF2", false, ["deriveBits"]);
  const salt = enc.encode("mnemonic" + passphrase.normalize("NFKD"));
  return new Uint8Array(await subtle.deriveBits({ name: "PBKDF2", hash: "SHA-512", salt, iterations: 2048 }, key, 512));
}

// ---- The signing key (Ed25519) ----------------------------------------------

// WebCrypto imports a raw Ed25519 private key only wrapped as PKCS#8: this
// fixed 16-byte header followed by the 32-byte key.
const PKCS8_ED25519 = Uint8Array.from([0x30, 0x2e, 0x02, 0x01, 0x00, 0x30, 0x05, 0x06, 0x03, 0x2b, 0x65, 0x70, 0x04, 0x22, 0x04, 0x20]);

// The account's key pair from the 12 words: the seed narrowed to 32 bytes
// with HKDF, labelled so the same words would give a different key for any
// other purpose.
export async function keyPairFromMnemonic(mnemonic) {
  const seed = await mnemonicToSeed(mnemonic);
  const hkdf = await subtle.importKey("raw", seed, "HKDF", false, ["deriveBits"]);
  const privateBytes = new Uint8Array(await subtle.deriveBits(
    { name: "HKDF", hash: "SHA-256", salt: enc.encode("sats_ledger"), info: enc.encode("ed25519 signing key v1") }, hkdf, 256));

  const privateKey = await subtle.importKey("pkcs8", new Uint8Array([...PKCS8_ED25519, ...privateBytes]), { name: "Ed25519" }, true, ["sign"]);
  // A private key exported as JWK carries its public half in `x`.
  const { x } = await subtle.exportKey("jwk", privateKey);
  return { privateKey, publicKey: x };
}

export async function sign(privateKey, message) {
  return b64url(await subtle.sign({ name: "Ed25519" }, privateKey, enc.encode(message)));
}

// The exact texts the server checks (lib/sats_ledger/signing.ex). Any change
// here must be made there too, or every signature fails.
export const messages = {
  payment: (from, to, amount, key) => `sats_ledger payment v1\nfrom:${from}\nto:${to}\namount:${amount}\nkey:${key}`,
  // lightningLimit is 0 when the agent may not pay over Lightning.
  grant: (account, name, limit, lightningLimit, nonce) =>
    `sats_ledger agent grant v2\naccount:${account}\nname:${name}\ndaily_limit:${limit}\nlightning_daily_limit:${lightningLimit}\nnonce:${nonce}`,
};

// ---- Keeping the words on this device with a passkey ------------------------

const PRF_SALT = enc.encode("sats_ledger wallet seal v1");

// Whether this browser could make a passkey at all. PRF support is only known
// once one is made: browsers do not say in advance.
export const passkeysAvailable = () => !!globalThis.PublicKeyCredential;

// Creates a passkey for this wallet and returns its id, or null if the
// passkey cannot produce a PRF secret (then the words cannot be sealed by it).
export async function createPasskey(accountName) {
  const cred = await navigator.credentials.create({
    publicKey: {
      rp: { name: "sats ledger" },
      user: { id: crypto.getRandomValues(new Uint8Array(16)), name: accountName, displayName: accountName },
      challenge: crypto.getRandomValues(new Uint8Array(32)),
      pubKeyCredParams: [{ type: "public-key", alg: -8 }, { type: "public-key", alg: -7 }, { type: "public-key", alg: -257 }],
      authenticatorSelection: { residentKey: "required", userVerification: "required" },
      extensions: { prf: {} },
    },
  });
  return cred.getClientExtensionResults().prf?.enabled ? b64url(cred.rawId) : null;
}

// Asks for the passkey and turns its PRF output into an AES-GCM key.
async function passkeyAesKey(credentialId) {
  const assertion = await navigator.credentials.get({
    publicKey: {
      challenge: crypto.getRandomValues(new Uint8Array(32)),
      allowCredentials: [{ type: "public-key", id: unb64url(credentialId) }],
      userVerification: "required",
      extensions: { prf: { eval: { first: PRF_SALT } } },
    },
  });
  const secret = assertion.getClientExtensionResults().prf?.results?.first;
  if (!secret) throw new Error("This passkey cannot unlock the wallet (no PRF support).");
  const hkdf = await subtle.importKey("raw", secret, "HKDF", false, ["deriveKey"]);
  return subtle.deriveKey({ name: "HKDF", hash: "SHA-256", salt: new Uint8Array(), info: enc.encode("seal") },
    hkdf, { name: "AES-GCM", length: 256 }, false, ["encrypt", "decrypt"]);
}

// Seals the words' entropy with the passkey. What is stored is unreadable
// without that passkey (and the person's fingerprint, face or PIN).
export async function seal(credentialId, entropy) {
  const key = await passkeyAesKey(credentialId);
  const iv = crypto.getRandomValues(new Uint8Array(12));
  const sealed = await subtle.encrypt({ name: "AES-GCM", iv }, key, entropy);
  return { credentialId, iv: b64url(iv), sealed: b64url(sealed) };
}

export async function unseal({ credentialId, iv, sealed }) {
  const key = await passkeyAesKey(credentialId);
  return new Uint8Array(await subtle.decrypt({ name: "AES-GCM", iv: unb64url(iv) }, key, unb64url(sealed)));
}

// ---- A PIN, with the server's help ------------------------------------------
// A 6-digit PIN is too few values to protect the words alone, so the AES key
// is made from the PIN and a random secret the server gives out only for the
// right PIN (and wipes after 5 wrong ones). A copy of this browser's storage
// can't be opened without the server.
async function pinAesKey(secret, pin) {
  const ikm = await subtle.importKey("raw", unb64url(secret), "HKDF", false, ["deriveKey"]);
  return subtle.deriveKey({ name: "HKDF", hash: "SHA-256", salt: new Uint8Array(), info: enc.encode(`pin-seal:${pin}`) },
    ikm, { name: "AES-GCM", length: 256 }, false, ["encrypt", "decrypt"]);
}

export async function sealWithPin(secret, pin, entropy) {
  const iv = crypto.getRandomValues(new Uint8Array(12));
  const sealed = await subtle.encrypt({ name: "AES-GCM", iv }, await pinAesKey(secret, pin), entropy);
  return { iv: b64url(iv), sealed: b64url(sealed) };
}

export async function unsealWithPin(secret, pin, { iv, sealed }) {
  const key = await pinAesKey(secret, pin);
  return new Uint8Array(await subtle.decrypt({ name: "AES-GCM", iv: unb64url(iv) }, key, unb64url(sealed)));
}

export { hex };
