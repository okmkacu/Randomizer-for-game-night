const err = document.getElementById("err");
const $ = id => document.getElementById(id);

async function rpc(name, args = {}) {
  const headers = { apikey: SUPABASE_KEY, "Content-Type": "application/json" };
  if (SUPABASE_KEY.startsWith("eyJ")) headers.Authorization = "Bearer " + SUPABASE_KEY;
  const r = await fetch(`${SUPABASE_URL}/rest/v1/rpc/${name}`, {
    method: "POST", headers, body: JSON.stringify(args), signal: AbortSignal.timeout(10000) });
  const text = await r.text();
  const data = text ? JSON.parse(text) : null;
  if (!r.ok) throw new Error(data?.message || "Request failed");
  return data;
}

// text passed as a child is never parsed as HTML
function el(tag, props = {}, ...kids) {
  const n = document.createElement(tag);
  for (const [k,v] of Object.entries(props)) k.startsWith("on") ? n[k] = v : n.setAttribute(k, v);
  n.append(...kids);
  return n;
}

// run fn every 2.5s; connection errors show and clear by themselves
function poll(fn) {
  let failed = false;
  const tick = async () => {
    try { await fn(); if (failed) err.textContent = ""; failed = false; }
    catch (e) { failed = true; err.textContent = "Connection problem: " + e.message; }
    setTimeout(tick, 2500);
  };
  tick();
}

// custom team names; pages still work if names.sql has not been run
let NAMES = {};
async function loadNames() { try { NAMES = await rpc("gn_names"); } catch {} }
const tname = t => NAMES[t] || "Team " + t;
