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

// The PixInsight project that the #gui pxproject scripts work on: one for the whole page, kept
// by the server (in the file "project" beside the config, where the scripts read it too).
let project = { path: "", views: [] };
const projectName = () => project.path.replace(/^.*\//, "").replace(/\.pxiproject$/, "");
function showProject() {
  const b = $("#pxproject");
  b.textContent = project.path ? "Project: " + projectName() : "No PixInsight project";
  b.classList.toggle("none", !project.path);
  b.title = project.path ? project.path + (project.error ? "\n" + project.error : "") + "\nClick to choose another"
    : "Choose the PixInsight project (a .pxiproject folder) that the project scripts work on";
  $("#pxproject-clear").hidden = !project.path;
}
async function setProject(path) {
  try { project = await api("/api/project", { path }); } catch (e) { banner(e.message); return; }
  banner("");
  showProject();
  if (current?.script.pxproject) selectScript(current.script, current.cmd(), current.cwd());
}
async function chooseProject() {
  const p = await pick("folder", project.path ? project.path.replace(/\/[^/]*$/, "") : prefs.get("pi-gui.cwd") || home);
  if (p) await setProject(p);
}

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
    + (o.invert ? " (when No)" : ""),
  o.desc,
  ...Object.entries(o.choice_notes || {}).map(([v, n]) => `\n${choiceText(o, v)}: ${n}`)].filter(Boolean).join("\n");
const titleOf = (s) => s.title || s.name;
// A field's name in the form: its label= hint, else one made from --long-name or NAME.
const cap = (t) => t.charAt(0).toUpperCase() + t.slice(1);
const labelOf = (f) => f.label || cap(f.long ? f.long.slice(2).replace(/-/g, " ") : f.name.toLowerCase().replace(/_/g, " "));
const choiceText = (o, v) => (o.choice_labels && o.choice_labels[v]) || v;
// The summary's first sentence, as a sentence.
const sentence = (t) => (t.charAt(0).toUpperCase() + t.slice(1)).replace(/(\.|:)(\s.*)?$/s, "") + ".";

// A field's description, as a sentence's start.
const descText = (t) => cap(t.replace(/\s*\(required\)\s*$/, ""));
const esc = (t) => t.replace(/[&<>]/g, (c) => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;" })[c]);
const icon = (path) => { const d = h("span"); d.innerHTML = `<svg viewBox="0 0 24 24" fill="currentColor" aria-hidden="true"><path d="${path}"/></svg>`; return d.firstChild; };
const FOLDER_ICON = "M3 6.5A1.5 1.5 0 0 1 4.5 5h4.6l2 2h8.4A1.5 1.5 0 0 1 21 8.5v9a1.5 1.5 0 0 1-1.5 1.5h-15A1.5 1.5 0 0 1 3 17.5z";
const FILE_ICON = "M6 2.5h8l4.5 4.5v13A1.5 1.5 0 0 1 17 21.5H6A1.5 1.5 0 0 1 4.5 20V4A1.5 1.5 0 0 1 6 2.5zm7.5 1v4h4z";

// The help, with its headings, options and argument names picked out.
const helpHtml = (t) => esc(t)
  .replace(/^(Usage:|Exit codes:)/gm, '<span class="t-head">$1</span>')
  .replace(/(^|[\s,[(])(--?[a-z][\w-]*)/g, '$1<span class="t-flag">$2</span>')
  .replace(/\b([A-Z][A-Z0-9_]{2,})\b(?![^<]*>)/g, '<span class="t-arg">$1</span>');

// A dropdown of the images in the PixInsight project, for an argument or option marked view.
// A value that isn't in the project (typed in the command line, or the project changed) is
// kept and shown as such, so the problems line can say so.
function viewSelect(get, set, required) {
  const sel = h("select", { class: "view-select", onchange: () => set(sel.value) });
  const fill = () => {
    const v = get();
    const items = [h("option", { value: "", text: !project.path ? "— choose a PixInsight project first —"
      : project.views.length ? (required ? "— choose an image —" : "None") : "— the project has no images —" })];
    for (const id of project.views) items.push(h("option", { value: id, text: id }));
    if (v && !project.views.includes(v)) items.push(h("option", { value: v, text: `${v} (not in the project)` }));
    sel.replaceChildren(...items);
    sel.value = v;
    sel.classList.toggle("need", required && !v);
  };
  return { sel, fill };
}

// --- the script's card ----------------------------------------------------------------------
function selectScript(script, cmd, cwd) {
  const s = script;
  current = { script: s, model: emptyModel() };
  prefs.set("pi-gui.script", s.name);
  $("#script").value = s.name;
  $("#script .placeholder")?.remove();
  const one = new Map();
  for (const g of s.one_of) for (const o of g.options) one.set(o, g);
  const controls = [];   // each puts the model's value into its control
  const groups = [];
  const group = (title) => { const g = h("div", { class: "group" }, h("h3", { text: title })); groups.push(g); return g; };
  const row = (g, label, ctl, { req, flag, title } = {}) => g.append(
    h("label", { class: "f-label" + (req ? " req" : ""), title }, h("span", { class: "lbl", text: label }), flag && h("small", { text: flag })),
    ctl);
  const base = () => cwdIn.value;

  // The help, over the card.
  const helpBtn = h("button", { type: "button", class: "btn small", "aria-pressed": "false",
    title: "The script's whole help (Esc closes it)" }, "? Help");
  const helpPre = h("pre");
  helpPre.innerHTML = helpHtml(s.help);
  const helpOver = h("div", { class: "help-over", hidden: true }, helpPre);
  current.toggleHelp = (on = helpOver.hidden) => { helpOver.hidden = !on; helpBtn.setAttribute("aria-pressed", String(on)); };
  helpBtn.onclick = () => current.toggleHelp();

  // A script whose form would be nothing but its tasks (pi-mount-asiair.sh): a big button for
  // each task, which runs it; no command line.
  const onlyTasks = s.tasks.length && s.nocwd && !s.args.length && !s.one_of.length
    && s.options.every((o) => o.omit || o.long === "--dry-run" || o.long === "--help");
  let taskSel = null;
  if (onlyTasks) {
    group("Run").append(h("div", { class: "actions" }, s.tasks.map((t) => {
      const [main, rest] = t.name.split(/,\s*(.*)/s);
      return h("button", { type: "button", class: "btn action", title: [s.name, ...t.args].map(shQuote).join(" "),
        onclick: () => { setModel(taskModel(s, t), true); run(false); } },
        h("b", { text: main }), rest && h("small", { text: cap(rest) }));
    })));
  } else if (s.tasks.length) {
    taskSel = h("select", { onchange: () => { const t = s.tasks[taskSel.value]; if (t) setModel(taskModel(s, t), true); } },
      h("option", { value: "", text: "— choose a common job, or fill in the form —" }),
      s.tasks.map((t, i) => h("option", { value: i, text: t.name })));
    row(group("Task"), "Task", h("div", { class: "f-ctl" }, h("div", { class: "line" }, taskSel),
      h("div", { class: "desc", text: "A shortcut that fills in the form for a common job; change any field afterwards." })));
  }

  // The fields marked top.
  const top = s.options.filter((o) => o.top && !o.omit);
  if (top.length) { const g = group("What"); for (const o of top) optionRow(g, o); }

  // Where: the run-in folder and the arguments. A folder argument that defaults to the run-in
  // folder (#gui arg NAME cwd) is shown as the run-in folder itself: the job runs there, and the
  // argument is left out of the command. A script that doesn't care where it runs (#gui nocwd)
  // has no run-in folder: its jobs run in the home folder, or, run again, where that job ran.
  const here = s.args.find((a) => a.cwd);
  const where = group("Where");
  if (s.pxproject) row(where, "PixInsight project", h("div", { class: "f-ctl" },
    h("div", { class: "line" }, h("span", { class: "project-name" + (project.path ? "" : " none"),
      text: project.path || "None chosen", title: project.error || "" }),
      h("button", { type: "button", class: "btn", onclick: chooseProject }, project.path ? "Change…" : "Choose…")),
    h("div", { class: "desc", text: project.error ? project.error
      : "The project the job works on, chosen at the top of the page. Close it in PixInsight first: the job saves it." })),
    { req: true });
  const cwdIn = h("input", { type: "text", spellcheck: "false", value: cwd || (s.nocwd ? home : lastCwd(s) || home),
    onchange: () => { if (cwdIn.value.trim() && !s.nocwd) keepCwd(s, cwdIn.value.trim()); } });
  if (!s.nocwd) row(where, here ? labelOf(here) : "Run in folder", h("div", { class: "f-ctl path" },
    h("div", { class: "line" }, cwdIn, h("button", { type: "button", class: "btn",
      onclick: async () => { const p = await pick("folder", cwdIn.value); if (p) { cwdIn.value = p; cwdIn.onchange(); } } }, "Browse…")),
    h("div", { class: "desc", text: here ? `${descText(here.desc || "")}. The job runs in this folder, as if you'd cd'd there first.`.replace(/^\. /, "")
      : "The folder the script runs in, as if you'd cd'd there first." })),
    { req: true, title: here ? tip(here) : "" });
  s.args.forEach((a, i) => {
    if (a.cwd) return;
    if (a.view) {
      const vs = viewSelect(() => current.model.pos[i] || "", (v) => { current.model.pos[i] = v; fromForm(); }, !a.optional);
      controls.push(vs.fill);
      return row(where, labelOf(a), h("div", { class: "f-ctl" }, h("div", { class: "line" }, vs.sel),
        a.desc && h("div", { class: "desc", text: descText(a.desc) })), { req: !a.optional, flag: a.name, title: tip(a) });
    }
    const choices = a.choices;
    const listId = choices ? "dl-" + s.name.replace(/\W/g, "") + i : null;
    const input = h("input", { type: "text", spellcheck: "false", list: listId,
      placeholder: a.optional ? (a.shown || "optional") : "required",
      oninput: () => { current.model.pos[i] = input.value; fromForm(); } });
    controls.push(() => { if (document.activeElement !== input) input.value = current.model.pos[i] || ""; });
    row(where, labelOf(a) + (a.many ? " …" : ""), h("div", { class: "f-ctl" + (a.pick ? " path" : "") },
      h("div", { class: "line" }, input, pickButton(a.pick, input, base)),
      listId && h("datalist", { id: listId }, choices.map((c) => h("option", { value: c, label: choiceText(a, c) }))),
      a.desc && h("div", { class: "desc", text: descText(a.desc) })),
    { req: !a.optional, flag: a.name, title: tip(a) });
  });

  // Settings: every other option.
  const settings = group("Settings");
  const groupsDone = new Set();
  for (const o of s.options) {
    if (o.omit || o.top || o.long === "--dry-run" || o.long === "--help") continue;
    const g = one.get(o.long);
    if (g) { if (!groupsDone.has(g)) { groupsDone.add(g); oneOfRow(settings, g); } continue; }
    optionRow(settings, o);
  }

  function optionRow(g, o) {
    const flag = o.long + (o.value ? " " + o.value : "") + (o.invert ? " when No" : "");
    // invert: the help describes --no-x, which is what No gives.
    const desc = o.desc ? h("div", { class: "desc", text: (o.invert ? "No: " : "") + (o.invert ? descText(o.desc).replace(/^./, (c) => c.toLowerCase()) : descText(o.desc)) }) : null;
    const set = (v) => { if (v === "" || v === false || v == null) delete current.model.opts[o.long]; else current.model.opts[o.long] = v; fromForm(); };
    const opts = { req: o.required, flag, title: tip(o) };
    if (!o.value) {
      // invert: the switch says the positive thing and is Yes by default; No gives --no-x.
      const cb = h("input", { type: "checkbox", onchange: () => set(o.invert ? !cb.checked : cb.checked) });
      const state = h("span", { class: "state" });
      controls.push(() => {
        cb.checked = o.invert ? !current.model.opts[o.long] : !!current.model.opts[o.long];
        state.textContent = cb.checked ? "Yes" : "No";
      });
      return row(g, labelOf(o), h("div", { class: "f-ctl" },
        h("label", { class: "switch" }, cb, h("span", { class: "track" }), state), desc), opts);
    }
    let ctl;
    let note = null;
    if (o.view) {
      const vs = viewSelect(() => current.model.opts[o.long] || "", set, !!o.required);
      controls.push(vs.fill);
      return row(g, labelOf(o), h("div", { class: "f-ctl" }, h("div", { class: "line" }, vs.sel), desc), opts);
    }
    if (o.choices) {
      // The first entry gives no value: the default (named as the script's default), or, when
      // a choice is required, nothing yet. other: Custom… takes a value of one's own.
      const CUSTOM = "__custom__";
      const items = [];
      if (!o.required) items.push(["", o.shown ? `${choiceText(o, o.shown)} (default)` : "Default"]);
      for (const c of o.choices) if (o.required || c !== o.shown) items.push([c, choiceText(o, c)]);
      if (o.other) items.push([CUSTOM, "Custom…"]);
      const custom = o.other ? h("input", { type: "text", class: "custom", spellcheck: "false", hidden: true,
        placeholder: "your own value", oninput: () => set(custom.value.trim() ? custom.value : "") }) : null;
      let customOn = false;
      if (o.choice_notes && Object.keys(o.choice_notes).length) note = h("div", { class: "note", hidden: true });
      const choose = (v) => {
        if (v === CUSTOM) {
          customOn = true;
          set(custom.value.trim() ? custom.value : "");
          custom.focus();
        } else { customOn = false; set(v); }
      };
      const short = items.length <= 5 && items.every(([, t]) => t.length <= 18);
      let show;
      if (short) {
        const seg = h("div", { class: "seg", role: "radiogroup" });
        const btns = items.map(([v, t]) => h("button", { type: "button", role: "radio", text: t,
          title: o.choice_notes?.[v || o.shown] || "", onclick: () => choose(v) }));
        seg.append(...btns);
        show = (sel) => { btns.forEach((b, i) => b.setAttribute("aria-checked", String(items[i][0] === sel))); seg.classList.toggle("need", !!o.required && !sel); };
        ctl = seg;
      } else {
        const sel = h("select", { onchange: () => choose(sel.value) },
          o.required && h("option", { value: "", text: "— choose —" }),
          items.map(([v, t]) => h("option", { value: v, text: t, title: o.choice_notes?.[v || o.shown] || "" })));
        show = (v) => {
          if (v && v !== CUSTOM && !o.choices.includes(v)) sel.append(h("option", { value: v, text: v }));
          sel.value = v;
        };
        ctl = sel;
      }
      controls.push(() => {
        const v = current.model.opts[o.long] || "";
        const known = v === "" || o.choices.includes(v);
        if (o.other && !known) customOn = true;
        if (o.other && known && v !== "" && document.activeElement !== custom) customOn = false;
        const sel = customOn ? CUSTOM : (!o.required && v === o.shown ? "" : v);
        show(sel);
        if (custom) {
          custom.hidden = !customOn;
          if (!known && document.activeElement !== custom) custom.value = v;
        }
        if (note) {
          const n = o.choice_notes[sel || o.shown];
          note.hidden = !n || customOn;
          if (n) note.textContent = `${choiceText(o, sel || o.shown)}: ${n}`;
        }
      });
      ctl = [ctl, custom];
    } else {
      const input = h("input", { type: "text", spellcheck: "false",
        placeholder: o.repeat ? "a, b, … (comma-separated)" : o.many ? "words, space-separated" : o.shown || "",
        oninput: () => {
          const v = input.value.trim();
          if (o.repeat) set(v ? v.split(",").map((x) => x.trim()).filter(Boolean) : "");
          else if (o.many) { try { set(v ? shSplit(v) : ""); } catch { /* wait for the quote to close */ } }
          else set(input.value);
        } });
      controls.push(() => {
        if (document.activeElement === input) return;
        const v = current.model.opts[o.long];
        input.value = v === undefined ? "" : Array.isArray(v) ? (o.repeat ? v.join(", ") : v.map(shQuote).join(" ")) : v;
      });
      ctl = [input, pickButton(o.pick, input, base)];
    }
    row(g, labelOf(o), h("div", { class: "f-ctl" + (o.pick ? " path" : "") }, h("div", { class: "line" }, ctl), note, desc), opts);
  }

  // A one-of group: segmented buttons. Its first gives none of the options: the neither= label
  // (the script's default), unless one is required.
  function oneOfRow(g, grp) {
    const byLong = Object.fromEntries(s.options.map((o) => [o.long, o]));
    const [word, why] = (grp.neither || "neither: the script decides").split(/:\s*(.*)/s);
    const items = [...(grp.required ? [] : [["", `${cap(word)} (default)`]]), ...grp.options.map((l) => [l, labelOf(byLong[l])])];
    const seg = h("div", { class: "seg", role: "radiogroup" });
    const btns = items.map(([v, t]) => h("button", { type: "button", role: "radio", text: t,
      title: v ? `${v}: ${byLong[v].desc}` : why || "", onclick: () => {
        for (const l of grp.options) delete current.model.opts[l];
        if (v) current.model.opts[v] = true;
        fromForm();
      } }));
    seg.append(...btns);
    const desc = h("div", { class: "desc" });
    controls.push(() => {
      const v = grp.options.find((l) => current.model.opts[l]) || "";
      btns.forEach((b, i) => b.setAttribute("aria-checked", String(items[i][0] === v)));
      seg.classList.toggle("need", grp.required && !v);
      desc.textContent = v ? descText(byLong[v].desc || "") : grp.required ? "Choose one." : cap(why || "the script decides");
    });
    row(g, grp.label || grp.options.join(" / "), h("div", { class: "f-ctl" }, seg, desc),
      { req: grp.required, flag: grp.options.join(" | ") });
  }

  // The command line and the buttons.
  const cmd_ = h("textarea", { rows: 2, spellcheck: "false", "aria-label": "Command", oninput: () => fromText() });
  const probs = h("div", { class: "problems" });
  const dry = s.options.find((o) => o.long === "--dry-run");
  const runbar = h("div", { class: "runbar" },
    h("label", { text: "Command — edit it and the form follows" }), cmd_,
    h("div", { class: "buttons" },
      dry && h("button", { type: "button", class: "btn", title: dry.desc, onclick: () => run(true) }, "Dry run"),
      h("button", { type: "button", class: "btn primary", onclick: () => run(false) }, "▶ Run")),
    probs);
  let note = "";

  function setModel(m, fromTask) {
    current.model = m;
    controls.forEach((f) => f());
    cmd_.value = cmdText(s, m);
    afterChange(fromTask);
  }
  function fromForm() {
    note = "";
    controls.forEach((f) => f());
    cmd_.value = cmdText(s, current.model);
    afterChange();
  }
  function fromText() {
    let words;
    try { words = shSplit(cmd_.value); } catch (e) { note = e.message; showProblems(); return; }
    if (words.length && words[0].replace(/^.*\//, "") !== s.name) {
      note = `the command must start with ${s.name}`;
      showProblems();
      return;
    }
    note = "";
    current.model = absorb(modelFrom(s, words.slice(1)));
    controls.forEach((f) => f());
    afterChange();
  }
  function afterChange(fromTask) {
    saveForm(s, current.model);
    if (taskSel && !fromTask) {
      const now = tokensFrom(s, current.model).join("\0");
      const i = s.tasks.findIndex((t) => tokensFrom(s, taskModel(s, t)).join("\0") === now);
      taskSel.value = i < 0 ? "" : String(i);
    }
    showProblems();
  }
  function showProblems() {
    const m = current.model, msgs = [];
    if (note) msgs.push(note);
    if (m.extra.length) msgs.push(`not in ${s.name}'s help: ${m.extra.join(" ")}`);
    const p = current.problems();
    if (p.length) msgs.push("To run: " + p.join("; "));
    probs.textContent = msgs.join(" · ");
  }
  current.fromForm = fromForm;
  current.cwd = () => cwdIn.value;
  current.cmd = () => cmd_.value;
  current.shake = () => probs.animate([{ transform: "translateX(-4px)" }, { transform: "translateX(4px)" }, { transform: "none" }], 200);
  current.problems = () => {
    const m = current.model, out = [];
    if (s.pxproject && !project.path) out.push("choose a PixInsight project (top bar)");
    s.args.forEach((a, i) => {
      if (!a.cwd && !a.optional && !a.many && !m.pos[i]) out.push(`${labelOf(a)} is required`);
      else if (a.view && m.pos[i] && project.views.length && !project.views.includes(m.pos[i]))
        out.push(`the project has no image ${m.pos[i]}`);
    });
    for (const o of s.options) if (o.view && m.opts[o.long] && project.views.length && !project.views.includes(m.opts[o.long]))
      out.push(`the project has no image ${m.opts[o.long]}`);
    for (const o of s.options) if (o.required && !m.opts[o.long]) out.push(`choose ${labelOf(o)}`);
    for (const g of s.one_of) if (g.required && !g.options.some((o) => m.opts[o]))
      out.push(`choose ${g.label || g.options.join(" or ")}`);
    return out;
  };
  current.withDry = () => {
    const m = structuredClone(current.model);
    m.opts["--dry-run"] = true;
    return cmdText(s, m);
  };
  current.confirms = () => Object.entries(s.confirm).filter(([o]) => current.model.opts[o]).map(([, q]) => q);

  $("#card").replaceChildren(
    h("div", { class: "card-head" }, h("h2", { text: titleOf(s) }), h("span", { class: "chip", text: s.name }), helpBtn),
    h("div", { class: "card-body" },
      h("p", { class: "summary", text: sentence(s.summary) }),
      h("div", { class: "form-scroll" }, h("div", { class: "form-grid" }, groups.filter((g) => g.children.length > 1))),
      onlyTasks ? null : runbar,
      helpOver));

  let words = null;
  if (cmd) { try { words = shSplit(cmd).slice(1); } catch { words = null; } }
  setModel(absorb(words ? modelFrom(s, words) : startModel(s)));

  // A command that names the cwd argument (run again, or typed): it becomes the folder field.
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
  return h("button", { type: "button", class: "btn", onclick: async () => {
    const start = input.value ? (input.value.startsWith("/") ? input.value : base() + "/" + input.value) : base();
    const p = await pick(kind, start);
    if (p) { input.value = p; input.dispatchEvent(new Event("input")); }
  } }, "Browse…");
}

async function run(dry) {
  if (!current) return;
  const problems = current.problems();
  if (problems.length) { current.shake(); banner("To run: " + problems.join("; ")); return; }
  if (!dry) for (const q of current.confirms()) if (!confirm(q)) return;
  const cmd = dry ? current.withDry() : current.cmd();
  try {
    const j = await api("/api/run", { cmd, cwd: current.cwd() });
    if (!current.script.nocwd) keepCwd(current.script, current.cwd());
    banner("");
    selected = j.id;
    refreshJobs();
  } catch (e) {
    banner(e.status === 409 ? e.message : "Couldn't start it: " + e.message);
  }
}

// --- folder picker --------------------------------------------------------------------------
function pick(kind, start) {
  const dlg = $("#browser"), list = $("#browser-list"), pathIn = $("#browser-path");
  let chosenFile = "", shown = "";
  $("#browser-title").textContent = kind === "file" ? "Choose a file" : "Choose a folder";
  $("#browser-choose").textContent = kind === "file" ? "Choose this file" : "Choose this folder";
  const join = (dir, n) => dir.replace(/\/$/, "") + "/" + n;
  async function go(path) {
    let d;
    try { d = await api("/api/browse?files=" + (kind === "file" ? 1 : 0) + "&path=" + encodeURIComponent(path)); }
    catch { return; }
    shown = pathIn.value = d.path;
    chosenFile = "";
    $("#browser-up").onclick = () => go(d.parent);
    const parts = d.path.split("/").filter(Boolean), crumbs = [h("button", { text: "/", onclick: () => go("/") })];
    parts.forEach((p, i) => {
      if (i) crumbs.push(h("span", { text: "/" }));
      crumbs.push(h("button", { text: p, onclick: () => go("/" + parts.slice(0, i + 1).join("/")) }));
    });
    $("#crumbs").replaceChildren(...crumbs);
    list.replaceChildren(
      ...d.dirs.map((n) => h("li", { class: "dir", onclick: () => go(join(d.path, n)) }, icon(FOLDER_ICON), n)),
      ...d.files.map((n) => h("li", { class: "file", onclick: (ev) => {
        list.querySelectorAll(".file").forEach((li) => li.classList.remove("on"));
        ev.currentTarget.classList.add("on");
        chosenFile = pathIn.value = join(d.path, n);
      }, ondblclick: () => { chosenFile = join(d.path, n); done(chosenFile); } }, icon(FILE_ICON), n)));
    if (d.error) list.append(h("li", { class: "note-line", text: d.error }));
    else if (!list.children.length) list.append(h("li", { class: "note-line", text: kind === "file" ? "Nothing in here" : "No folders in here" }));
  }
  // Recent: the folders the scripts last ran in. Places: home and the top.
  const recent = [...new Set(Object.entries(prefs.all).filter(([k]) => k.startsWith("pi-gui.cwd")).map(([, v]) => v))].slice(0, 12);
  $("#recent").replaceChildren(...(recent.length ? recent.map((p) => h("button", { type: "button", title: p, text: p.replace(/^.*\/(?=.)/, ""), onclick: () => go(p) }))
    : [h("span", { class: "desc", text: "None yet" })]));
  $("#places").replaceChildren(h("button", { type: "button", title: home, text: "Home", onclick: () => go(home) }),
    h("button", { type: "button", title: "/", text: "Top (/)", onclick: () => go("/") }));
  pathIn.onkeydown = (ev) => { if (ev.key === "Enter") { ev.preventDefault(); go(pathIn.value); } };
  let resolve;
  const done = (v) => { const r = resolve; resolve = null; dlg.close(); if (r) r(v); };
  $("#browser-cancel").onclick = () => done(null);
  $("#browser-choose").onclick = () => done(kind === "file" ? (chosenFile || (pathIn.value !== shown ? pathIn.value : null)) : pathIn.value);
  return new Promise((r) => {
    resolve = r;
    dlg.onclose = () => { if (resolve) { const x = resolve; resolve = null; x(null); } };
    go(start || home);
    dlg.showModal();
  });
}

// --- jobs -----------------------------------------------------------------------------------
const jobs = new Map();   // id -> the server's summary of it
const tabs = new Map();   // id -> its tab's elements
let selected = null;      // the job shown under the tabs
let view = null;          // its elements
let logFilter = "all";

function fmtTime(sec) {
  sec = Math.max(0, Math.round(sec));
  const hh = Math.floor(sec / 3600), mm = Math.floor(sec / 60) % 60, ss = sec % 60;
  return (hh ? hh + ":" + String(mm).padStart(2, "0") : mm) + ":" + String(ss).padStart(2, "0");
}
const elapsed = (j) => fmtTime((j.ended || Date.now() / 1000) - j.started);
const jobTitle = (j) => { const s = scripts.find((x) => x.name === j.script); return s ? titleOf(s) : j.script; };
const stateWord = (j) => (j.status === "ok" ? "done" : j.status);

function progressBar(j, el) {
  el = el || h("div", { class: "progress" }, h("div"));
  const p = j.progress;
  el.className = "progress" + (j.status === "running" ? (p ? "" : " ind") : j.status === "ok" ? " done" : " bad");
  el.firstChild.style.width = (p ? p.pct : 100) + "%";
  return el;
}

// One job's output, kept up to date while it runs: under the tabs, and in the Full log window.
class LogView {
  constructor(box, pre, partial) {
    Object.assign(this, { box, pre, partial, id: null, next: 0, busy: false, follow: true, onfollow: null });
    box.addEventListener("scroll", () => {
      this.follow = box.scrollTop + box.clientHeight >= box.scrollHeight - 8;
      if (this.onfollow) this.onfollow(this.follow);
    });
  }
  show(id) {
    this.id = id; this.next = 0; this.follow = true;
    this.pre.replaceChildren();
    this.partial.textContent = "";
    this.poll(true);
  }
  async poll(force) {
    const id = this.id;
    if (id === null || this.busy) return;
    const j = jobs.get(id);
    if (!force && j && j.status !== "running" && this.next >= j.lines) return;
    this.busy = true;
    try {
      const d = await api(`/api/jobs/${id}/output?from=${this.next}`);
      if (this.id !== id) return;
      const frag = document.createDocumentFragment();
      if (d.start > this.next)
        frag.append(h("span", { class: "gap", text: `… ${d.start - this.next} earlier lines aren't kept here: the log file has them all\n` }));
      for (const line of d.lines) {
        const cls = /^(error|\*\*\* Error)|\berror: /i.test(line) ? "err" : /^(warning|\*\* Warning)|\bwarning: /i.test(line) ? "warn" : null;
        frag.append(h("span", { class: cls, text: line + "\n" }));
      }
      this.pre.append(frag);
      this.partial.textContent = d.partial;
      this.next = d.next;
      if (this.follow) this.box.scrollTop = this.box.scrollHeight;
    } catch { /* the next poll */ } finally { this.busy = false; }
  }
}

function tab(j) {
  let t = tabs.get(j.id);
  if (!t) {
    t = {};
    t.el = h("button", { type: "button", class: "tab", role: "tab", title: `${j.cmd}\nin ${j.cwd}`, onclick: () => { selected = j.id; renderJobs(); } },
      t.dot = h("span", { class: "dot" }), h("span", { class: "t-title", text: jobTitle(j) }),
      t.time = h("span", { class: "t-time" }), h("span", { class: "t-sub", text: j.project || j.cwd.replace(/^.*\/(?=.)/, "") }),
      t.bar = h("div", { class: "progress" }, h("div")));
    tabs.set(j.id, t);
  }
  t.dot.className = "dot " + j.status;
  t.time.textContent = elapsed(j);
  t.bar.hidden = j.status !== "running";
  progressBar(j, t.bar);
  t.el.setAttribute("aria-selected", String(j.id === selected));
  return t;
}

function buildJob(j) {
  const v = { id: j.id };
  const box = h("div", { class: "log" + (prefs.get("pi-gui.wrap") === "1" ? " wrap" : ""), "data-filter": logFilter },
    v.pre = h("pre"), v.partial = h("span", { class: "partial" }));
  const follow = h("input", { type: "checkbox", checked: true, onchange: () => {
    v.log.follow = follow.checked;
    if (follow.checked) box.scrollTop = box.scrollHeight;
  } });
  const filters = [["all", "All"], ["warn", "Warnings"], ["err", "Errors"]];
  const seg = h("div", { class: "seg", role: "radiogroup" });
  seg.append(...filters.map(([f, t]) => h("button", { type: "button", role: "radio", text: t, "aria-checked": String(f === logFilter),
    onclick: () => {
      logFilter = f;
      box.dataset.filter = f;
      seg.querySelectorAll("button").forEach((b, i) => b.setAttribute("aria-checked", String(filters[i][0] === f)));
    } })));
  $("#job").replaceChildren(
    h("div", { class: "job-top" },
      h("h3", { text: jobTitle(j) }), v.pill = h("span", { class: "pill" }),
      h("div", { class: "tools" },
        v.stop = h("button", { type: "button", class: "btn small danger", onclick: () => stopJob(j.id) }, "■ Stop"),
        h("button", { type: "button", class: "btn small", title: "Put this command in the form", onclick: () => reuse(j.cmd, j.cwd) }, "↻ Again"),
        h("button", { type: "button", class: "btn small", title: "The whole log, in a wide window", onclick: () => openLog(j.id) }, "⤢ Full log"))),
    h("div", { class: "job-meta" }, v.time = h("span"), h("span", { text: "in " + j.cwd }), v.meaning = h("span")),
    h("div", { class: "job-cmd", text: j.cmd }),
    v.prog = h("div", { class: "prog-row" }, v.plabel = h("span", { class: "lbl" }), v.pct = h("span", { class: "pct" }), v.bar = h("div", { class: "progress" }, h("div"))),
    v.results = h("div", { class: "results" }),
    h("div", { class: "log-tools" }, seg,
      h("label", { class: "check", title: "Keep the newest line in view" }, follow, "Follow"),
      h("label", { class: "check" }, h("input", { type: "checkbox", checked: box.classList.contains("wrap"), onchange: (e) => {
        box.classList.toggle("wrap", e.target.checked);
        prefs.set("pi-gui.wrap", e.target.checked ? "1" : "0");
      } }), "Wrap"),
      h("span", { class: "file", title: "Everything the job wrote is also kept in this file", text: j.log || "" })),
    box);
  v.log = new LogView(box, v.pre, v.partial);
  v.log.onfollow = (on) => { follow.checked = on; };
  view = v;
  v.log.show(j.id);
}

function updateJob(j) {
  const v = view;
  v.pill.className = "pill " + j.status;
  v.pill.textContent = stateWord(j);
  v.time.textContent = j.status === "running" ? `running ${elapsed(j)}`
    : `${stateWord(j)} at ${new Date(j.ended * 1000).toTimeString().slice(0, 5)}, after ${elapsed(j)}`;
  let meaning = "";
  if (j.status === "stopped") meaning = "stopped" + (j.exit !== null ? ` (exit ${j.exit})` : "");
  else if (j.exit !== null && j.exit !== 0) meaning = `exit ${j.exit}` + (j.meaning ? `: ${j.meaning}` : "");
  v.meaning.textContent = meaning;
  v.meaning.className = j.status === "failed" ? "bad" : j.status;
  const p = j.progress;
  v.prog.hidden = j.status !== "running";
  v.plabel.textContent = p ? p.label : j.tail || "Running";
  v.plabel.title = v.plabel.textContent;
  v.pct.textContent = p ? p.pct + "%" : "";
  progressBar(j, v.bar);
  const rs = j.results || [], shown = rs.map((r) => r.level + " " + r.text).join("\n");
  if (v.results.dataset.shown !== shown) {
    v.results.dataset.shown = shown;
    v.results.replaceChildren(...rs.map((r) => h("div", { class: "result " + r.level, text: r.text })));
  }
  v.stop.hidden = j.status !== "running";
  v.stop.textContent = j.stops ? "■ Stop harder" : "■ Stop";
}

function renderJobs() {
  const list = [...jobs.values()].sort((a, b) => b.id - a.id);
  if (selected !== null && !jobs.has(selected)) selected = null;
  if (selected === null && list.length) selected = (list.find((j) => j.status === "running") || list[0]).id;
  const bar = $("#tabs");
  for (const [id, t] of tabs) if (!jobs.has(id)) { t.el.remove(); tabs.delete(id); }
  list.forEach((j, i) => {
    const t = tab(j);
    if (bar.children[i] !== t.el) bar.insertBefore(t.el, bar.children[i] || null);
  });
  if (selected === null) {
    view = null;
    $("#job").replaceChildren(h("p", { class: "empty", text: "No jobs yet. Fill in the form and press Run." }));
  } else {
    const j = jobs.get(selected);
    if (!view || view.id !== j.id) buildJob(j);
    updateJob(j);
    view.log.poll();
  }
  // The running count, and the window's title: what's running, how far along.
  const running = list.filter((j) => j.status === "running");
  const r = $("#running");
  r.replaceChildren(...(running.length ? [h("span", { class: "dot running" }), h("b", { text: running.length }), " running"] : ["Nothing running"]));
  r.disabled = !running.length;
  const withPct = running.find((j) => j.progress);
  document.title = withPct ? `${withPct.progress.pct}% ${jobTitle(withPct)} · Pyx`
    : running.length ? `${running.length} running · Pyx` : "Pyx";
}

async function refreshJobs() {
  let d;
  try { d = await api("/api/jobs"); } catch { return; }
  jobs.clear();
  for (const j of d.jobs) jobs.set(j.id, j);
  renderJobs();
  if (fullLog.id !== null) { logHead(); fullLog.poll(); }
}

async function stopJob(id) {
  try { jobs.set(id, await api(`/api/jobs/${id}/stop`, {})); renderJobs(); } catch (e) { banner(e.message); }
}

function reuse(cmd, cwd) {
  let name;
  try { name = shSplit(cmd)[0]; } catch { return; }
  const s = scripts.find((x) => x.name === name);
  if (s) selectScript(s, cmd, cwd);
}

// The Full log window: one job's whole output, wide.
const fullLog = new LogView($("#log-box"), $("#log-out"), $("#log-partial"));
function openLog(id) {
  const dlg = $("#log");
  fullLog.id = id;
  logHead();
  if (!dlg.open) dlg.showModal();
  fullLog.show(id);
}
function logHead() {
  const j = jobs.get(fullLog.id);
  $("#log-title").textContent = j ? `${jobTitle(j)} · #${j.id}` : `#${fullLog.id}`;
  $("#log-state").textContent = j ? stateWord(j) : "";
  $("#log-state").className = "pill " + (j ? j.status : "");
  $("#log-cmd").textContent = j ? j.cmd : "";
  $("#log-cmd").title = j ? "in " + j.cwd : "";
  $("#log-file").textContent = j ? j.log : "";
}
$("#log-wrap").onchange = (e) => $("#log-box").classList.toggle("wrap", e.target.checked);
$("#log-close").onclick = () => $("#log").close();
$("#log").addEventListener("close", () => { fullLog.id = null; });
$("#log").addEventListener("click", (e) => { if (e.target === e.currentTarget) e.currentTarget.close(); });
$("#log-copy").onclick = async (e) => {
  const b = e.currentTarget;
  try { await navigator.clipboard.writeText($("#log-out").textContent + $("#log-partial").textContent); b.textContent = "Copied"; }
  catch { b.textContent = "Couldn't copy"; }
  setTimeout(() => (b.textContent = "Copy"), 1500);
};

// --- the page's look: theme, font size, and the split between the card and the jobs ----------
function setupLook() {
  const root = document.documentElement, theme = $("#theme"), size = $("#fontsize");
  if (!["dark", "light", "matrix"].includes(root.dataset.theme)) root.dataset.theme = "dark";
  theme.value = root.dataset.theme;
  theme.onchange = () => { root.dataset.theme = theme.value; prefs.set("pi-gui.theme", theme.value); };
  for (let px = 8; px <= 26; px++) size.append(h("option", { value: px, text: `${px} px` }));
  size.value = String(parseInt(getComputedStyle(root).fontSize, 10) || 14);
  size.onchange = () => { root.style.fontSize = size.value + "px"; prefs.set("pi-gui.font", size.value); };

  const main = $("#main"), split = $("#splitter");
  new ResizeObserver(() => main.classList.toggle("wide", main.clientWidth >= 1500)).observe(main);
  let saved = {};
  try { saved = JSON.parse(prefs.get("pi-gui.split")) || {}; } catch { /* the default */ }
  const apply = () => {
    if (saved.h) main.style.setProperty("--form-h", `min(${saved.h}px, 100% - 10rem)`);
    if (saved.w) main.style.setProperty("--form-w", `min(${saved.w}px, 100% - 23rem)`);
  };
  apply();
  split.addEventListener("pointerdown", (e) => {
    split.setPointerCapture(e.pointerId);
    split.classList.add("drag");
    const r = main.getBoundingClientRect(), wide = main.classList.contains("wide");
    const move = (ev) => {
      if (wide) saved.w = Math.round(Math.max(400, Math.min(r.width - 360, ev.clientX - r.left - 12)));
      else saved.h = Math.round(Math.max(220, Math.min(r.height - 160, ev.clientY - r.top - 12)));
      apply();
    };
    const up = () => {
      split.classList.remove("drag");
      split.removeEventListener("pointermove", move);
      prefs.set("pi-gui.split", JSON.stringify(saved));
    };
    split.addEventListener("pointermove", move);
    split.addEventListener("pointerup", up, { once: true });
  });
  split.addEventListener("dblclick", () => {
    saved = {};
    main.style.removeProperty("--form-h");
    main.style.removeProperty("--form-w");
    prefs.set("pi-gui.split", "{}");
  });
}

// --- start ----------------------------------------------------------------------------------
async function loadScripts() {
  const d = await api("/api/scripts");
  scripts = d.scripts; home = d.home;
  // The dropdown, grouped by each script's #gui section line.
  const kids = [];
  let grp = null;
  for (const s of scripts) {
    if (s.section) kids.push(grp = h("optgroup", { label: s.section }));
    else if (s.section === "") grp = null;
    const opt = h("option", { value: s.name, text: titleOf(s), title: sentence(s.summary) });
    if (grp) grp.append(opt); else kids.push(opt);
  }
  const sel = $("#script");
  sel.replaceChildren(h("option", { class: "placeholder", value: "", text: "Choose a script…", disabled: true }), ...kids);
  sel.value = current ? current.script.name : "";
  sel.onchange = () => { const s = scripts.find((x) => x.name === sel.value); if (s) selectScript(s); };
  const errs = $("#script-errors");
  errs.hidden = !d.errors.length;
  errs.textContent = `⚠ ${d.errors.length} script${d.errors.length === 1 ? "" : "s"} couldn't be read`;
  errs.title = d.errors.join("\n");
  errs.onclick = () => banner(d.errors.join("\n"));
}

$("#pxproject").onclick = chooseProject;
$("#pxproject-clear").onclick = () => setProject("");
$("#running").onclick = () => {
  const r = [...jobs.values()].filter((j) => j.status === "running").sort((a, b) => b.id - a.id);
  if (!r.length) return;
  const i = r.findIndex((j) => j.id === selected);
  selected = r[(i + 1) % r.length].id;   // each click, the next running job
  renderJobs();
};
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
$("#clear").onclick = async () => { await api("/api/clear", {}).catch(() => {}); refreshJobs(); };
document.addEventListener("keydown", (e) => {
  if (e.key === "Escape" && current?.toggleHelp && !document.querySelector("dialog[open]")) current.toggleHelp(false);
});

(async () => {
  try { await prefs.load(); } catch (e) { banner("Couldn't read the remembered values: " + e.message); }
  setupLook();
  try { project = await api("/api/project"); } catch { /* shown as none */ }
  showProject();
  try { await loadScripts(); } catch (e) { banner("Couldn't read the scripts: " + e.message); }
  const want = decodeURIComponent(location.hash.slice(1)) || prefs.get("pi-gui.script");
  const first = scripts.find((x) => x.name === want);
  if (first) selectScript(first);
  refreshJobs();
  setInterval(() => { if (!stopped) refreshJobs(); }, 1000);
  setInterval(() => { if (!stopped && !document.hidden) api("/api/ping").catch(() => {}); }, 5000);
})();
