// pyx's page: the scripts' forms, the command line and the jobs. See docs/gui-design.md.
"use strict";

const $ = (sel, el = document) => el.querySelector(sel);
const h = (tag, attrs = {}, ...kids) => {
  const el = document.createElement(tag);
  for (const [k, v] of Object.entries(attrs)) {
    if (v === null || v === undefined || v === false) continue;
    if (k.startsWith("on")) el.addEventListener(k.slice(2), v);
    else if (k === "class") el.className = v;
    else if (k === "text") el.textContent = v;
    else el.setAttribute(k, v === true ? "" : v);
  }
  for (const kid of kids.flat()) if (kid !== null && kid !== undefined && kid !== false)
    el.append(kid instanceof Node ? kid : document.createTextNode(kid));
  return el;
};

let scripts = [], home = "/", current = null, stopped = false;

// --- server ---------------------------------------------------------------------------------
async function api(path, body) {
  const opts = { headers: { "X-PI-Key": window.PI_KEY } };
  if (body !== undefined) {
    opts.method = "POST";
    opts.headers["Content-Type"] = "application/json";
    opts.body = JSON.stringify(body);
  }
  let r;
  try { r = await fetch(path, opts); }
  catch (e) { serverGone(); throw e; }
  const data = await r.json().catch(() => ({}));
  if (!r.ok) { const e = new Error(data.error || r.statusText); e.status = r.status; e.data = data; throw e; }
  return data;
}

function serverGone() {
  if (stopped) return;
  stopped = true;
  $("#stopped").hidden = false;
}

function banner(text, kind = "error") {
  const b = $("#banner");
  b.textContent = text;
  b.className = "banner" + (kind === "info" ? " info" : "");
  b.hidden = !text;
  clearTimeout(banner.t);
  if (text) banner.t = setTimeout(() => (b.hidden = true), kind === "info" ? 4000 : 12000);
}

// --- shell words ----------------------------------------------------------------------------
function shSplit(s) {
  const out = [];
  let cur = null, i = 0;
  while (i < s.length) {
    const c = s[i];
    if (/\s/.test(c)) { if (cur !== null) { out.push(cur); cur = null; } i++; continue; }
    if (c === "#" && cur === null) break;
    if (cur === null) cur = "";
    if (c === "'") {
      const j = s.indexOf("'", i + 1);
      if (j < 0) throw new Error("a ' is not closed");
      cur += s.slice(i + 1, j); i = j + 1;
    } else if (c === '"') {
      i++;
      while (i < s.length && s[i] !== '"') {
        if (s[i] === "\\" && i + 1 < s.length && '"\\$`'.includes(s[i + 1])) { cur += s[i + 1]; i += 2; }
        else cur += s[i++];
      }
      if (i >= s.length) throw new Error('a " is not closed');
      i++;
    } else if (c === "\\") {
      if (i + 1 < s.length) cur += s[i + 1];
      i += 2;
    } else { cur += c; i++; }
  }
  if (cur !== null) out.push(cur);
  return out;
}

const shQuote = (s) => /^[A-Za-z0-9_\-+=.,:/@%^~]+$/.test(s) ? s : "'" + s.replace(/'/g, `'\\''`) + "'";

// The same rules as split_command in scripts.py.
function splitCommand(script, tokens) {
  const opts = {};
  for (const o of script.options) { opts[o.long] = o; if (o.short) opts[o.short] = o; }
  const options = [], positional = [], unknown = [];
  for (let i = 0; i < tokens.length; i++) {
    const t = tokens[i];
    if (t === "--") { positional.push(...tokens.slice(i + 1)); break; }
    const eq = t.indexOf("=");
    const name = eq > 0 ? t.slice(0, eq) : t;
    if (t.startsWith("-") && t.length > 1 && !/^-\d+(\.\d+)?$/.test(t)) {
      const o = opts[eq > 0 ? name : t];
      if (!o) { unknown.push(t); continue; }
      if (!o.value) { options.push([o.long, null]); continue; }
      if (o.many) { options.push([o.long, tokens.slice(i + 1)]); break; }
      if (eq > 0) options.push([o.long, t.slice(eq + 1)]);
      else if (i + 1 < tokens.length) options.push([o.long, tokens[++i]]);
      else unknown.push(t);
    } else positional.push(t);
  }
  return { options, positional, unknown };
}

// --- a script's form ------------------------------------------------------------------------
// The model: opts[long] = true (a flag), "value", or [values] (repeat or many);
// pos[i] = the i-th argument ("" if not given); extra = words the help doesn't know.
function emptyModel() { return { opts: {}, pos: [], extra: [] }; }

function modelFrom(script, tokens) {
  const m = emptyModel(), byLong = Object.fromEntries(script.options.map((o) => [o.long, o]));
  const p = splitCommand(script, tokens);
  for (const [long, val] of p.options) {
    const o = byLong[long];
    if (!o.value) m.opts[long] = true;
    else if (o.many) m.opts[long] = val;
    else if (o.repeat) (m.opts[long] = m.opts[long] || []).push(val);
    else m.opts[long] = val;
  }
  const args = script.args;
  p.positional.forEach((v, i) => {
    if (i < args.length) m.pos[i] = v;
    else if (args.length && args[args.length - 1].many) m.pos[args.length - 1] += " " + shQuote(v);
    else m.extra.push(v);
  });
  m.extra.push(...p.unknown);
  return m;
}

function tokensFrom(script, m) {
  const out = [], tail = [];
  for (const o of script.options) {
    const v = m.opts[o.long];
    if (v === undefined || v === false || v === "" || (Array.isArray(v) && !v.length)) continue;
    if (!o.value) out.push(o.long);
    else if (o.many) tail.push(o.long, ...v);
    else if (o.repeat) for (const x of v) out.push(o.long, x);
    else out.push(o.long, v);
  }
  const args = script.args;
  // An optional argument can't be skipped while a later one is given: fill in what's needed.
  let last = -1;
  m.pos.forEach((v, i) => { if (v) last = i; });
  for (let i = 0; i <= last; i++) {
    const v = m.pos[i] || "";
    if (args[i] && args[i].many) { try { out.push(...shSplit(v)); } catch { out.push(v); } }
    else out.push(v || (args[i] && args[i].optional ? "." : ""));
  }
  return [...out, ...m.extra, ...tail];
}

const cmdText = (script, m) => [script.name, ...tokensFrom(script, m)].map(shQuote).join(" ");

// Remembered values (the form's fields, folders, the last script): kept by the server in
// gui-prefs.json beside the config, read once when the page opens. Not in the browser's own
// storage: the server takes a new port each time it starts, and the browser keeps that per port.
const prefs = {
  all: {},
  get(k) { return Object.hasOwn(this.all, k) ? this.all[k] : null; },
  set(k, v) {
    if (this.all[k] === v) return;
    this.all[k] = v;
    api("/api/prefs", { set: { [k]: v } }).catch(() => {});
  },
  async load() {
    this.all = (await api("/api/prefs")).prefs || {};
    // Bring over what this browser remembered before (from the page's old local storage).
    const old = {};
    for (let i = 0; i < localStorage.length; i++) {
      const k = localStorage.key(i);
      if (k.startsWith("pi-gui.") && !Object.hasOwn(this.all, k)) old[k] = localStorage.getItem(k);
    }
    if (Object.keys(old).length) {
      Object.assign(this.all, old);
      await api("/api/prefs", { set: old }).catch(() => {});
    }
  },
};

function cwdKey(script) { return "pi-gui.cwd." + script.name; }
// The run-in folder: the one last used with this script, else the one last used with any.
const lastCwd = (script) => prefs.get(cwdKey(script)) || prefs.get("pi-gui.cwd");
function keepCwd(script, cwd) {
  prefs.set(cwdKey(script), cwd);
  prefs.set("pi-gui.cwd", cwd);
}

// The form keeps each field's last value (in this browser), except a field that's worked out
// afresh (fill=), one marked fresh (an override or a one-off), one that asks before running
// (confirm), one left out of the form (omit), and --dry-run.
const formKey = (script) => "pi-gui.form." + script.name;
const kept = (script, o) => !(o.fresh || o.fill || o.omit || script.confirm[o.long] || o.long === "--dry-run");
function saveForm(script, m) {
  const opts = {};
  for (const o of script.options) if (kept(script, o) && m.opts[o.long] !== undefined) opts[o.long] = m.opts[o.long];
  const pos = script.args.map((a, i) => (a.fresh ? "" : m.pos[i] || ""));
  prefs.set(formKey(script), JSON.stringify({ opts, pos }));
}

// Values the page works out for "#gui option --x fill=NAME" (FILLS in scripts.py).
const FILLS = {
  night() {   // the date of this night's dusk: today, or before noon, yesterday
    const d = new Date();
    if (d.getHours() < 12) d.setDate(d.getDate() - 1);
    return `${d.getFullYear()}${String(d.getMonth() + 1).padStart(2, "0")}${String(d.getDate()).padStart(2, "0")}`;
  },
  year: () => String(new Date().getFullYear()),
};

// The form's starting values: the last ones kept, and the fills. For a task, only the fields
// with values: its switches are the task's own.
function startModel(script, valuesOnly = false) {
  const m = emptyModel();
  let saved = {};
  try { saved = JSON.parse(prefs.get(formKey(script))) || {}; } catch { /* start empty */ }
  for (const o of script.options) {
    const v = saved.opts?.[o.long];
    if (v !== undefined && kept(script, o) && !(valuesOnly && !o.value)) m.opts[o.long] = v;
    if (o.fill === "default") { if (o.shown) m.opts[o.long] = o.shown; }   // filled in, not a hint
    else if (o.fill && FILLS[o.fill]) m.opts[o.long] = FILLS[o.fill]();
  }
  (saved.pos || []).forEach((v, i) => { if (v && script.args[i] && !script.args[i].fresh) m.pos[i] = v; });
  return m;
}

// A task: the starting values, with the task's own on top.
function taskModel(script, task) {
  const m = startModel(script, true), t = modelFrom(script, task.args);
  // A dropdown of options (one-of) the task doesn't set keeps what's chosen on screen.
  const now = current && current.script === script ? current.model.opts : {};
  for (const g of script.one_of)
    if (!g.options.some((o) => t.opts[o])) for (const o of g.options) if (now[o]) m.opts[o] = now[o];
  Object.assign(m.opts, t.opts);
  t.pos.forEach((v, i) => { if (v) m.pos[i] = v; });
  m.extra.push(...t.extra);
  return m;
}

// A field's tooltip: the option as the help names it, its description, and what each of its
// dropdown entries means (#gui choice).
const tip = (o) => [(o.long ? `${o.long}${o.short ? ", " + o.short : ""}${o.value ? " " + o.value : ""}` : o.name)
    + (o.invert ? " (when unticked)" : ""),
  o.desc,
  ...Object.entries(o.choice_notes || {}).map(([v, n]) => `\n${choiceText(o, v)}: ${n}`)].filter(Boolean).join("\n");
const titleOf = (s) => s.title || s.name;
// A field's name in the form: its label= hint, else one made from --long-name or NAME.
const cap = (t) => t.charAt(0).toUpperCase() + t.slice(1);
const labelOf = (f) => f.label || cap(f.long ? f.long.slice(2).replace(/-/g, " ") : f.name.toLowerCase().replace(/_/g, " "));
const choiceText = (o, v) => (o.choice_labels && o.choice_labels[v]) || v;
// The summary's first sentence, as a sentence.
const sentence = (t) => (t.charAt(0).toUpperCase() + t.slice(1)).replace(/(\.|:)(\s.*)?$/s, "") + ".";

function selectScript(script, cmd, cwd) {
  current = { script, model: emptyModel(), fromForm: () => fromForm() };
  prefs.set("pi-gui.script", script.name);
  document.querySelectorAll("#scripts li").forEach((li) => li.classList.toggle("on", li.dataset.name === script.name));
  const pane = $("#form-pane");
  pane.replaceChildren();
  const s = script;
  const one = new Map();
  for (const g of s.one_of) for (const o of g.options) one.set(o, g);

  // Header.
  const descs = h("input", { type: "checkbox", checked: prefs.get("pi-gui.descs") === "1",
    onchange: () => { prefs.set("pi-gui.descs", descs.checked ? "1" : "0"); pane.classList.toggle("show-desc", descs.checked); } });
  pane.classList.toggle("show-desc", descs.checked);
  pane.append(
    h("div", { class: "title" }, h("h3", { text: titleOf(s) }), h("span", { class: "script-name", text: s.name }),
      h("label", { class: "descs", title: "Show each field's description under it, as well as in its tooltip" }, descs, "Descriptions")),
    h("p", { class: "summary", title: sentence(s.summary), text: sentence(s.summary) }));
  const taskSel = h("select", { id: "task", onchange: () => {
    const t = s.tasks[taskSel.value];
    if (t) setModel(taskModel(s, t), true);
  } }, h("option", { value: "", text: "— choose a task —" }),
    s.tasks.map((t, i) => h("option", { value: i, text: t.name })));
  // A folder argument that defaults to the run-in folder (#gui arg NAME cwd) is shown as the
  // run-in folder itself: the job runs there, and the argument is left out of the command.
  const here = s.args.find((a) => a.cwd);
  // A script that doesn't care where it runs (#gui nocwd) has no run-in row: its jobs run in the
  // home folder, or, run again from Recent or a job's Again, where that job ran.
  const cwdIn = h("input", { id: "cwd", spellcheck: "false",
    value: cwd || (s.nocwd ? home : lastCwd(s) || home),
    onchange: () => { if (cwdIn.value.trim() && !s.nocwd) keepCwd(s, cwdIn.value.trim()); } });
  // The task (if the script has any), the fields marked top, then the folder and the arguments.
  const controls = [];
  if (s.tasks.length) pane.append(h("div", { class: "row", title: "A shortcut: fills in the form for a common job. Change any field after choosing one." },
    h("label", { for: "task", text: "Task" }), h("div", { class: "field" }, taskSel)));
  const top = s.options.filter((o) => o.top && !o.omit);
  if (top.length) pane.append(h("div", { class: "opts top" }, top.map((o) => optionRow(s, o, controls, () => cwdIn.value))));
  if (!s.nocwd) pane.append(
    h("div", { class: "row", title: here
      ? tip(here) + "\nThe script runs in this folder, as if you'd cd'd there first."
      : "The folder the script runs in, as if you'd cd'd there first" },
      h("label", { for: "cwd", text: here ? labelOf(here) : "Run in folder" }),
      h("div", { class: "field" }, cwdIn, h("button", { type: "button", class: "quiet small",
        onclick: async () => { const p = await pick("folder", cwdIn.value); if (p) { cwdIn.value = p; cwdIn.onchange(); } } }, "Browse…"))));

  s.args.forEach((a, i) => {
    if (a.cwd) return;
    const listId = a.choices ? "dl-" + s.name.replace(/\W/g, "") + i : null;
    const input = h("input", { spellcheck: "false", list: listId,
      placeholder: a.optional ? (a.shown || "optional") : "required",
      oninput: () => { current.model.pos[i] = input.value; fromForm(); } });
    if (listId) pane.append(h("datalist", { id: listId }, a.choices.map((c) => h("option", { value: c, label: choiceText(a, c) }))));
    controls.push(() => { input.value = current.model.pos[i] || ""; });
    pane.append(h("div", { class: "row", title: tip(a) },
      h("label", { text: labelOf(a) + (a.many ? " …" : "") }),
      h("div", { class: "field" }, input, pickButton(a.pick, input, () => cwdIn.value)),
      a.desc && h("div", { class: "desc", text: a.desc })));
  });

  // Options.
  const box = h("div", { class: "opts" });
  pane.append(box);
  const groupsDone = new Set();
  for (const o of s.options) {
    if (o.omit || o.top || o.long === "--dry-run") continue;
    const g = one.get(o.long);
    if (g) {
      if (groupsDone.has(g)) continue;
      groupsDone.add(g);
      box.append(groupBox(s, g, controls));
      continue;
    }
    box.append(optionRow(s, o, controls, () => cwdIn.value));
  }

  // Command line and buttons.
  const cmd_ = h("textarea", { id: "cmd", spellcheck: "false", rows: 2, oninput: () => fromText() });
  const note = h("div", { class: "note" });
  const dry = s.options.find((o) => o.long === "--dry-run");
  pane.append(h("div", { class: "cmd" }, h("label", { for: "cmd", text: "Command (you can edit it)" }), cmd_, note),
    h("div", { class: "actions" },
      dry && h("button", { class: "quiet", title: dry.desc, onclick: () => run(true) }, "Dry run"),
      h("button", { onclick: () => run(false) }, "Run")),
    h("details", { class: "help" }, h("summary", { text: "Help" }), h("pre", { text: s.help })));

  function setModel(m, fromTask) {
    current.model = m;
    controls.forEach((f) => f());
    cmd_.value = cmdText(s, m);
    afterChange(fromTask);
  }
  function fromForm() {
    cmd_.value = cmdText(s, current.model);
    afterChange();
  }
  function fromText() {
    let words;
    try { words = shSplit(cmd_.value); } catch (e) { note.textContent = e.message; return; }
    if (words.length && words[0].replace(/^.*\//, "") !== s.name) {
      note.textContent = `the command must start with ${s.name}`;
      return;
    }
    current.model = absorb(modelFrom(s, words.slice(1)));
    controls.forEach((f) => f());
    afterChange();
  }
  function afterChange(fromTask) {
    const m = current.model;
    saveForm(s, m);
    const msgs = [];
    if (m.extra.length) msgs.push(`not in ${s.name}'s help: ${m.extra.join(" ")}`);
    note.textContent = msgs.join("; ");
    if (!fromTask) {
      const now = tokensFrom(s, m).join("\0");
      const i = s.tasks.findIndex((t) => tokensFrom(s, taskModel(s, t)).join("\0") === now);
      taskSel.value = i < 0 ? "" : String(i);
    }
  }
  current.cwd = () => cwdIn.value;
  current.cmd = () => cmd_.value;
  current.problems = () => {
    const m = current.model, out = [];
    s.args.forEach((a, i) => { if (!a.optional && !a.many && !m.pos[i]) out.push(`${labelOf(a)} is required`); });
    for (const o of s.options) if (o.required && !m.opts[o.long]) out.push(`choose ${labelOf(o)}`);
    for (const g of s.one_of) if (g.required && !g.options.some((o) => m.opts[o]))
      out.push(`give one of ${g.options.join(", ")}`);
    return out;
  };
  current.withDry = () => {
    const m = structuredClone(current.model);
    m.opts["--dry-run"] = true;
    return cmdText(s, m);
  };
  current.confirms = () => Object.entries(s.confirm).filter(([o]) => current.model.opts[o]).map(([, q]) => q);

  let words = null;
  if (cmd) { try { words = shSplit(cmd).slice(1); } catch { words = null; } }
  setModel(absorb(words ? modelFrom(s, words) : startModel(s)));

  // A command that names the cwd argument (from Recent, or typed): it becomes the folder field.
  function absorb(m) {
    const i = s.args.indexOf(here);
    if (i < 0 || !m.pos[i]) return m;
    const v = m.pos[i].replace(/\/+$/, "") || "/";
    cwdIn.value = v.startsWith("/") ? v : cwdIn.value.replace(/\/+$/, "") + "/" + v;
    m.pos[i] = "";
    return m;
  }
}

function pickButton(kind, input, base) {
  if (!kind) return null;
  return h("button", { type: "button", class: "quiet small", onclick: async () => {
    const start = input.value ? (input.value.startsWith("/") ? input.value : base() + "/" + input.value) : base();
    const p = await pick(kind, start);
    if (p) { input.value = p; input.dispatchEvent(new Event("input")); }
  } }, "Browse…");
}

function optionRow(s, o, controls, base) {
  const label = h("label", { class: "flag", text: labelOf(o) });
  const desc = o.desc ? h("div", { class: "desc", text: o.desc }) : null;
  const set = (v) => { if (v === "" || v === false) delete current.model.opts[o.long]; else current.model.opts[o.long] = v; current.fromForm(); };
  if (!o.value) {
    // invert: the box says the positive thing and is ticked by default; unticked gives --no-x.
    const flagOn = () => (o.invert ? !cb.checked : cb.checked);
    const cb = h("input", { type: "checkbox", onchange: () => set(flagOn()) });
    controls.push(() => { cb.checked = o.invert ? !current.model.opts[o.long] : !!current.model.opts[o.long]; });
    const row = h("div", { class: "opt flagrow", title: tip(o) }, cb, label, desc);
    label.addEventListener("click", () => { cb.checked = !cb.checked; set(flagOn()); });
    label.style.cursor = "pointer";
    return row;
  }
  let input;
  const ph = o.shown || "";
  if (o.choices) {
    input = h("select", { onchange: () => set(input.value) },
      h("option", { value: "", text: o.required ? "— choose —" : o.shown ? `${choiceText(o, o.shown)} (default)` : "—" }),
      // The default is the first entry, so it isn't listed again.
      o.choices.filter((c) => o.required || c !== o.shown).map((c) => h("option", { value: c, text: choiceText(o, c) })));
    controls.push(() => {
      let v = current.model.opts[o.long] || "";
      if (!o.required && v === o.shown) v = "";
      if (v && !o.choices.includes(v)) input.append(h("option", { value: v, text: v }));
      input.value = v;
    });
  } else {
    input = h("input", { spellcheck: "false", placeholder: o.repeat ? "a, b, … (comma-separated)" : o.many ? "words, space-separated" : ph,
      oninput: () => {
        const v = input.value.trim();
        if (o.repeat) set(v ? v.split(",").map((x) => x.trim()).filter(Boolean) : "");
        else if (o.many) { try { set(v ? shSplit(v) : ""); } catch { /* wait for the quote to close */ } }
        else set(input.value);
      } });
    controls.push(() => {
      const v = current.model.opts[o.long];
      if (document.activeElement === input) return;
      input.value = v === undefined ? "" : Array.isArray(v) ? (o.repeat ? v.join(", ") : v.map(shQuote).join(" ")) : v;
    });
  }
  return h("div", { class: "opt" + (o.required ? " req" : ""), title: tip(o) }, label,
    h("div", { class: "field" }, input, pickButton(o.pick, input, base)), desc);
}

// A one-of group: a dropdown. Its first entry gives none of the options: "— choose —" when one
// is required, else the neither= label (the script's default).
function groupBox(s, g, controls) {
  const byLong = Object.fromEntries(s.options.map((o) => [o.long, o]));
  const [word, why] = (g.neither || "neither: the script decides").split(/:\s*(.*)/s);
  const sel = h("select", { onchange: () => {
    for (const o of g.options) delete current.model.opts[o];
    if (sel.value) current.model.opts[sel.value] = true;
    current.fromForm();
  } },
    h("option", { value: "", text: g.required ? "— choose —" : `${word} (default)`, title: g.required ? "" : why }),
    g.options.map((long) => h("option", { value: long, text: long, title: byLong[long].desc })));
  controls.push(() => { sel.value = g.options.find((o) => current.model.opts[o]) || ""; });
  const lines = [g.required ? "Choose one:" : "Choose one, or none:",
    ...(g.required ? [] : [`${word}: ${why || "the script decides"}`]),
    ...g.options.map((long) => `${long}: ${byLong[long].desc}`)];
  return h("div", { class: "opt" + (g.required ? " req" : ""), title: lines.join("\n") },
    h("label", { class: "flag", text: g.label || g.options.join(" / ") }), h("div", { class: "field" }, sel),
    h("div", { class: "desc", text: lines.slice(1).join("; ") }));
}

async function run(dry) {
  if (!current) return;
  const problems = current.problems();
  if (problems.length) { banner(problems.join("; ")); return; }
  if (!dry) for (const q of current.confirms()) if (!confirm(q)) return;
  const cmd = dry ? current.withDry() : current.cmd();
  try {
    const j = await api("/api/run", { cmd, cwd: current.cwd() });
    if (!current.script.nocwd) keepCwd(current.script, current.cwd());
    if (dry) openLog(j.id);   // a dry run's plan is its output
    banner("");
    refreshJobs();
    loadHistory();
  } catch (e) {
    banner(e.status === 409 ? e.message : "Couldn't start it: " + e.message);
  }
}

// --- folder picker --------------------------------------------------------------------------
function pick(kind, start) {
  const dlg = $("#browser"), list = $("#browser-list"), pathIn = $("#browser-path");
  let chosenFile = "";
  $("#browser-title").textContent = kind === "file" ? "Choose a file" : "Choose a folder";
  $("#browser-choose").textContent = kind === "file" ? "Choose this file" : "Choose this folder";
  async function go(path) {
    let d;
    try { d = await api("/api/browse?files=" + (kind === "file" ? 1 : 0) + "&path=" + encodeURIComponent(path)); }
    catch { return; }
    pathIn.value = d.path;
    chosenFile = "";
    $("#browser-up").onclick = () => go(d.parent);
    list.replaceChildren(
      ...d.dirs.map((n) => h("li", { class: "dir", text: n, onclick: () => go(d.path.replace(/\/$/, "") + "/" + n) })),
      ...d.files.map((n) => h("li", { class: "file", text: n, onclick: (ev) => {
        list.querySelectorAll(".file").forEach((li) => li.classList.remove("on"));
        ev.target.classList.add("on");
        chosenFile = d.path.replace(/\/$/, "") + "/" + n;
      }, ondblclick: () => { chosenFile = d.path.replace(/\/$/, "") + "/" + n; dlg.close("choose"); } })));
    if (d.error) list.append(h("li", { class: "file", text: d.error }));
  }
  pathIn.onkeydown = (ev) => { if (ev.key === "Enter") { ev.preventDefault(); go(pathIn.value); } };
  return new Promise((resolve) => {
    dlg.onclose = () => {
      if (dlg.returnValue !== "choose") return resolve(null);
      resolve(kind === "file" ? (chosenFile || null) : pathIn.value);
    };
    dlg.returnValue = "";
    go(start || home);
    dlg.showModal();
  });
}

// --- jobs -----------------------------------------------------------------------------------
const cards = new Map();   // id -> {el, pill, ...}

function fmtTime(sec) {
  sec = Math.max(0, Math.round(sec));
  const hh = Math.floor(sec / 3600), mm = Math.floor(sec / 60) % 60, ss = sec % 60;
  return (hh ? hh + ":" + String(mm).padStart(2, "0") : mm) + ":" + String(ss).padStart(2, "0");
}

function card(j) {
  let c = cards.get(j.id);
  if (!c) {
    c = {};
    c.el = h("div", { class: "job" },
      h("div", { class: "top" },
        h("span", { class: "id", text: "#" + j.id }),
        h("span", { class: "script", text: j.script }),
        c.pill = h("span", { class: "pill" }),
        c.time = h("span", { class: "time" })),
      h("div", { class: "jcmd", text: j.cmd, title: "in " + j.cwd }),
      c.results = h("div", { class: "results" }),
      c.bar = h("div", { class: "bar" }, h("div")),
      c.plabel = h("div", { class: "plabel" }),
      c.meaning = h("div", { class: "meaning" }),
      c.tail = h("div", { class: "tail" }),
      h("div", { class: "tools" },
        c.stop = h("button", { class: "quiet small", onclick: () => stopJob(j.id) }, "Stop"),
        h("button", { class: "quiet small", title: "Show everything the script wrote, in a wide window",
          onclick: () => openLog(j.id) }, "Log"),
        h("button", { class: "quiet small", title: "Put this command in the form", onclick: () => reuse(j.cmd, j.cwd) }, "Again")));
    cards.set(j.id, c);
  }
  return c;
}

function render(c, j) {
  c.last = j;
  c.el.className = "job " + j.status;
  c.pill.className = "pill " + j.status;
  c.pill.textContent = j.status === "ok" ? "done" : j.status;
  c.time.textContent = fmtTime(((j.ended || Date.now() / 1000) - j.started)) + (j.project ? " · " + j.project : "");
  const p = j.progress;
  c.bar.hidden = j.status !== "running" && !p;
  c.bar.classList.toggle("spin", j.status === "running" && !p);
  c.bar.firstChild.style.width = (p ? p.pct : 0) + "%";
  c.plabel.textContent = p ? `${p.pct}% ${p.label}` : "";
  c.plabel.hidden = !p;
  let meaning = "";
  if (j.status === "stopped") meaning = "Stopped" + (j.exit !== null ? ` (exit ${j.exit})` : "");
  else if (j.exit !== null && j.exit !== 0) meaning = `Exit ${j.exit}` + (j.meaning ? `: ${j.meaning}` : "");
  c.meaning.textContent = meaning;
  const rs = j.results || [], shown = rs.map((r) => r.level + " " + r.text).join("\n");
  if (c.results.dataset.shown !== shown) {
    c.results.dataset.shown = shown;
    c.results.replaceChildren(...rs.map((r) => h("div", { class: "result " + r.level, text: r.text })));
  }
  c.results.hidden = !rs.length;
  c.meaning.className = "meaning " + j.status;
  c.stop.hidden = j.status !== "running";
  c.stop.textContent = j.stops ? "Stop harder" : "Stop";
  // While it runs, the one line it's writing now; the whole output is under Log.
  c.tail.textContent = j.status === "running" && !p ? j.tail || "" : "";
  c.tail.title = c.tail.textContent;
  c.tail.hidden = !c.tail.textContent;
}

// The Log window: one job's whole output, wide, unwrapped unless asked, kept up to date while
// the job runs.
const log = { id: null, next: 0, busy: false };

function openLog(id) {
  const dlg = $("#log");
  log.id = id; log.next = 0;
  $("#log-out").replaceChildren();
  $("#log-partial").textContent = "";
  logHead();
  if (!dlg.open) dlg.showModal();
  refreshLog(true);
}

function logHead() {
  const j = cards.get(log.id)?.last;
  $("#log-title").textContent = j ? `#${j.id} ${j.script}` : `#${log.id}`;
  $("#log-state").textContent = j ? (j.status === "ok" ? "done" : j.status) : "";
  $("#log-state").className = "pill " + (j ? j.status : "");
  $("#log-cmd").textContent = j ? j.cmd : "";
  $("#log-cmd").title = j ? "in " + j.cwd : "";
  $("#log-file").textContent = j ? j.log : "";
}

async function refreshLog(force) {
  const dlg = $("#log"), id = log.id;
  if (!dlg.open || id === null || log.busy) return;
  const j = cards.get(id)?.last;
  if (!force && j && j.status !== "running" && log.next >= j.lines) return;
  log.busy = true;
  try {
    const d = await api(`/api/jobs/${id}/output?from=${log.next}`);
    if (log.id !== id) return;
    const box = $("#log-box"), atEnd = box.scrollTop + box.clientHeight >= box.scrollHeight - 8;
    const out = $("#log-out");
    if (d.start > log.next) out.append(`… ${d.start - log.next} earlier lines not kept here: the log file below has them all\n`);
    const frag = document.createDocumentFragment();
    for (const line of d.lines) {
      const cls = /^(error|ERROR|\*\*\* Error)/.test(line) ? "err" : /^(warning|WARNING|\*\* Warning)/i.test(line) ? "warn" : "";
      frag.append(cls ? h("span", { class: cls, text: line + "\n" }) : line + "\n");
    }
    out.append(frag);
    $("#log-partial").textContent = d.partial;
    log.next = d.next;
    if (atEnd || force) box.scrollTop = box.scrollHeight;
  } catch { /* next poll */ } finally { log.busy = false; }
}

$("#log-wrap").onchange = (e) => $("#log-box").classList.toggle("wrap", e.target.checked);
$("#log").addEventListener("close", () => { log.id = null; });
$("#log").addEventListener("click", (e) => { if (e.target === e.currentTarget) e.currentTarget.close(); });
$("#log-copy").onclick = async (e) => {
  const b = e.currentTarget;
  try { await navigator.clipboard.writeText($("#log-out").textContent + $("#log-partial").textContent); b.textContent = "Copied"; }
  catch { b.textContent = "Couldn't copy"; }
  setTimeout(() => (b.textContent = "Copy"), 1500);
};

async function refreshJobs() {
  let d;
  try { d = await api("/api/jobs"); } catch { return; }
  const pane = $("#jobs");
  const ids = new Set(d.jobs.map((j) => j.id));
  for (const [id, c] of cards) if (!ids.has(id)) { c.el.remove(); cards.delete(id); }
  if (!d.jobs.length) { pane.replaceChildren(h("p", { class: "empty", text: "No jobs yet." })); return; }
  $(".empty", pane)?.remove();
  const sorted = [...d.jobs].sort((a, b) => b.id - a.id);
  sorted.forEach((j, i) => {
    const c = card(j);
    render(c, j);
    if (pane.children[i] !== c.el) pane.insertBefore(c.el, pane.children[i] || null);
  });
  if (log.id !== null) { logHead(); refreshLog(); }
}

async function stopJob(id) {
  try { render(cards.get(id), await api(`/api/jobs/${id}/stop`, {})); } catch (e) { banner(e.message); }
}

function reuse(cmd, cwd) {
  let name;
  try { name = shSplit(cmd)[0]; } catch { return; }
  const s = scripts.find((x) => x.name === name);
  if (s) selectScript(s, cmd, cwd);
}

// --- start ----------------------------------------------------------------------------------
async function loadScripts() {
  const d = await api("/api/scripts");
  scripts = d.scripts; home = d.home;
  const items = [];
  scripts.forEach((s, i) => {
    if (s.section !== null && i) items.push(h("li", { class: "sep" }, s.section && h("span", { text: s.section })));
    items.push(h("li", { "data-name": s.name, title: `${sentence(s.summary)}\n\n${s.name}`, onclick: () => selectScript(s),
      text: titleOf(s) }));
  });
  $("#scripts").replaceChildren(...items);
  $("#script-errors").replaceChildren(...d.errors.map((e) => h("p", { text: e })));
  if (current) {
    const s = scripts.find((x) => x.name === current.script.name);
    if (s) document.querySelector(`#scripts li[data-name="${s.name}"]`)?.classList.add("on");
  }
}

async function loadHistory() {
  let d;
  try { d = await api("/api/history"); } catch { return; }
  $("#history").replaceChildren(...d.history.slice(0, 15).map((e) => {
    let words = [];
    try { words = shSplit(e.cmd); } catch { /* shown as is */ }
    const s = scripts.find((x) => x.name === words[0]);
    return h("li", { title: `${e.cmd}\nin ${e.cwd}`, onclick: () => reuse(e.cmd, e.cwd) },
      h("b", { text: s ? titleOf(s) : words[0] || e.cmd }), " " + words.slice(1).map(shQuote).join(" "));
  }));
  if (!d.history.length) $("#history").append(h("li", { class: "empty", text: "Nothing run yet." }));
}

$("#quit").onclick = async () => {
  try { await api("/api/quit", {}); }
  catch (e) {
    if (e.status !== 409) { banner(e.message); return; }
    const list = e.data.jobs.map((j) => `#${j.id} ${j.cmd}`).join("\n");
    if (!confirm(`These jobs are running:\n${list}\n\nStop them (as Ctrl-C would) and quit?`)) return;
    try { await api("/api/quit", { force: true }); } catch { /* it's going */ }
  }
  serverGone();
};
$("#clear").onclick = async () => { await api("/api/clear", {}); refreshJobs(); };

(async () => {
  try { await prefs.load(); } catch (e) { banner("Couldn't read the remembered values: " + e.message); }
  try { await loadScripts(); } catch (e) { banner("Couldn't read the scripts: " + e.message); }
  const want = decodeURIComponent(location.hash.slice(1)) || prefs.get("pi-gui.script");
  const first = scripts.find((x) => x.name === want);
  if (first) selectScript(first);
  loadHistory();
  refreshJobs();
  setInterval(() => { if (!stopped) refreshJobs(); }, 1000);
  setInterval(() => { if (!stopped && !document.hidden) api("/api/ping").catch(() => {}); }, 5000);
})();
