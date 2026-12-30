import { createClient } from "@supabase/supabase-js";

const url = import.meta.env.VITE_SUPABASE_URL as string | undefined;
const key = import.meta.env.VITE_SUPABASE_ANON_KEY as string | undefined;

// Read before createClient(), which consumes the URL fragment. Invited users arrive signed in but without a password.
const linkType = new URLSearchParams(window.location.hash.slice(1)).get("type");
export const mustSetPassword = linkType === "invite" || linkType === "recovery";

export const supabase = url && key ? createClient(url, key) : null;
