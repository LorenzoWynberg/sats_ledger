// Whether the wallet is unlocked, shared by every page of the site (the
// wallet at / and the live ledger at /ledger), so they behave the same.
//
// Unlocked means the 12 words' entropy is in this tab's sessionStorage,
// which the browser clears when the tab closes. It locks:
//   * on a hard reload of any page (navigating between pages keeps it),
//   * after IDLE_MS with no clicks, keys or scrolling,
//   * when the person presses Lock or signs out (clear()).

const KEY = "sats.unlocked"; // {entropy: hex, at: last activity, ms since epoch}
const IDLE_MS = 15 * 60 * 1000;

function read() {
  try { return JSON.parse(sessionStorage.getItem(KEY)); } catch { return null; }
}

// A reload of this page, as opposed to arriving from a link or Back.
const reloaded = performance.getEntriesByType("navigation")[0]?.type === "reload";
if (reloaded || (read() && Date.now() - read().at > IDLE_MS)) sessionStorage.removeItem(KEY);

export function save(entropyHex) {
  sessionStorage.setItem(KEY, JSON.stringify({ entropy: entropyHex, at: Date.now() }));
}

export function clear() {
  sessionStorage.removeItem(KEY);
}

// The saved entropy as bytes, or null when locked.
export function restore() {
  const state = read();
  return state ? Uint8Array.from(state.entropy.match(/../g), (h) => parseInt(h, 16)) : null;
}

export const isUnlocked = () => read() !== null;

// Counts activity as keeping it unlocked, and calls onLock once the page has
// been idle too long. Checked every 30 s, and when the tab comes back into
// view (a sleeping laptop runs no timers).
export function watchIdle(onLock) {
  const touch = () => {
    const state = read();
    if (state && Date.now() - state.at > 5000) sessionStorage.setItem(KEY, JSON.stringify({ ...state, at: Date.now() }));
  };
  for (const event of ["pointerdown", "keydown", "scroll", "touchstart"]) addEventListener(event, touch, { passive: true });

  const check = () => {
    const state = read();
    if (state && Date.now() - state.at > IDLE_MS) { clear(); onLock(); }
  };
  setInterval(check, 30000);
  document.addEventListener("visibilitychange", () => { if (!document.hidden) check(); });
}

// Where to go back to after unlocking, when a page sent the person to the
// wallet to unlock first (the live ledger does).
const NEXT = "sats.next";
export function sendToUnlock() {
  sessionStorage.setItem(NEXT, location.pathname + location.search);
  location.replace("/");
}
export function takeNext() {
  const next = sessionStorage.getItem(NEXT);
  sessionStorage.removeItem(NEXT);
  return next && next.startsWith("/") && !next.startsWith("//") ? next : null;
}
