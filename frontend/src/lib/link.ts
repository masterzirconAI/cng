/** What the address asks to open: `/?company=…&tab=documents&open=…`, as written in the e-mails. */
const asked = new URLSearchParams(window.location.search);
export const link = { company: asked.get("company") ?? "", tab: asked.get("tab") ?? "", open: asked.get("open") };

/** Followed once: the next visit starts normally. */
export function followed() {
  Object.assign(link, { company: "", tab: "", open: null });
  if (window.location.search) window.history.replaceState(null, "", window.location.pathname);
}
