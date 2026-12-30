import { useState } from "react";
import { api } from "./api";
import { Alert, useAction, useLoad } from "./ui";

type Value = boolean | number | string;
type Setting = {
  key: string; section: string; label: string; help: string; kind: "boolean" | "integer" | "amount" | "text"; scope: "platform" | "tenant";
  minimum: number | null; maximum: number | null; value: Value; inherited: Value; changed: boolean;
};
const show = (s: Setting) => (typeof s.inherited === "boolean" ? (s.inherited ? "oui" : "non") : s.inherited === "" ? "vide" : typeof s.inherited === "number" ? s.inherited.toLocaleString("fr-FR") : s.inherited);

/** Every setting the API gives, grouped by section. Each one is saved alone. */
export function SettingsForm({ path, platform }: { path: string; platform?: boolean }) {
  const { data, error, reload } = useLoad<{ items: Setting[] }>(path);
  const [notice, setNotice] = useState("");
  const { busy, error: saveError, run } = useAction();
  const save = (s: Setting, value: Value | null) => run(async () => {
    setNotice("");
    await api(`${path}/${s.key}`, { value }, "PUT");
    setNotice(`« ${s.label} » enregistré.`);
    reload();
  });
  const sections = [...new Set(data?.items.map((s) => s.section) ?? [])];
  return (
    <>
      <Alert>{error || saveError}</Alert>
      {notice && <div className="success banner" role="status">{notice}</div>}
      {!data && !error && <p>Chargement…</p>}
      {sections.map((section) => (
        <section className="panel" key={section} aria-label={section}>
          <h2>{section}</h2>
          <ul className="settings">
            {data!.items.filter((s) => s.section === section).map((s) => <Line key={`${s.key} ${s.value}`} setting={s} platform={platform} busy={busy} onSave={(v) => save(s, v)} />)}
          </ul>
        </section>
      ))}
    </>
  );
}

function Line({ setting: s, platform, busy, onSave }: { setting: Setting; platform?: boolean; busy: boolean; onSave: (value: Value | null) => void }) {
  const [text, setText] = useState(String(s.value));
  const id = `setting-${s.key}`;
  const changed = text !== String(s.value);
  return (
    <li>
      <div>
        <label htmlFor={id}>{s.label}</label>
        {s.help && <p>{s.help}</p>}
        <p>{platform ? "Par défaut" : "Valeur de CNG"} : {show(s)}{platform && s.scope === "tenant" && ". Chaque entreprise peut choisir la sienne."}{s.changed && <> <button type="button" className="link-button" disabled={busy} aria-label={`Rétablir ${s.label}`} onClick={() => onSave(null)}>Rétablir</button></>}</p>
      </div>
      {s.kind === "boolean"
        ? <input id={id} type="checkbox" disabled={busy} checked={s.value === true} onChange={(e) => onSave(e.target.checked)} />
        : <form onSubmit={(e) => { e.preventDefault(); onSave(s.kind === "text" ? text : Number(text)); }}>
            {s.kind === "text"
              ? <input id={id} maxLength={s.maximum ?? 200} value={text} onChange={(e) => setText(e.target.value)} />
              : <input id={id} type="number" required min={s.minimum ?? undefined} max={s.maximum ?? undefined} step={s.kind === "amount" ? "0.01" : 1} value={text} onChange={(e) => setText(e.target.value)} />}
            {changed && <button className="secondary" disabled={busy}>Enregistrer</button>}
          </form>}
    </li>
  );
}
