// Ein einziger Supabase-Client fuer die ganze App (auch die Turnier-Seiten,
// siehe tournament-app/js/supabase-client.js).
import { createClient } from 'https://cdn.jsdelivr.net/npm/@supabase/supabase-js@2.118.0/+esm';
import { SUPABASE_URL, SUPABASE_ANON_KEY } from '../tournament-app/js/config.js';

// Der Gratis-Server stockt manchmal 10-30 s. Lesende Anfragen (GET) brechen
// darum nach 12 s ab und starten einmal neu, statt die Seite leer zu lassen.
const TIMEOUT_MS = 12000;
async function fetchWithRetry(input, init = {}){
  const method = (init.method || 'GET').toUpperCase();
  if(init.signal) return fetch(input, init);
  if(method !== 'GET'){
    // Login-Erneuerung (Token) nicht ewig haengen lassen - auth-js versucht selbst neu
    if(!String(input?.url || input).includes('/auth/v1/token')) return fetch(input, init);
    const ctl = new AbortController();
    const t = setTimeout(() => ctl.abort(), 15000);
    try{ return await fetch(input, { ...init, signal: ctl.signal }); }
    finally{ clearTimeout(t); }
  }
  for(let attempt = 0; ; attempt++){
    const ctl = new AbortController();
    const t = setTimeout(() => ctl.abort(), TIMEOUT_MS);
    try{ return await fetch(input, { ...init, signal: ctl.signal }); }
    catch(err){ if(attempt >= 1 || err.name !== 'AbortError') throw err; }
    finally{ clearTimeout(t); }
  }
}

export const supabase = createClient(SUPABASE_URL, SUPABASE_ANON_KEY, {
  auth: { persistSession: true, autoRefreshToken: true, detectSessionInUrl: false },
  global: { fetch: fetchWithRetry },
});
