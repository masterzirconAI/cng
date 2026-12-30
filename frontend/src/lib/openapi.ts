/** The parts of the OpenAPI contract that the developer portal reads. */
export type Schema = {
  $ref?: string; type?: string; format?: string; enum?: unknown[]; const?: unknown; default?: unknown; example?: unknown;
  properties?: Record<string, Schema>; required?: string[]; items?: Schema; anyOf?: Schema[]; description?: string;
};
type Body = { content?: Record<string, { schema?: Schema }> };
export type Operation = {
  summary: string; description?: string; tags?: string[]; security?: unknown[]; deprecated?: boolean;
  parameters?: { name: string; in: string; required?: boolean; schema: Schema }[];
  requestBody?: Body; responses: Record<string, Body & { description: string }>;
  "x-permission"?: string; "x-feature"?: string;
};
export type Contract = {
  info: { title: string; version: string }; paths: Record<string, Record<string, Operation>>;
  components: { schemas: Record<string, Schema> };
};
export type Endpoint = Operation & { id: string; method: string; path: string; domain: string };

export const endpoints = (contract: Contract): Endpoint[] =>
  Object.entries(contract.paths).flatMap(([path, methods]) =>
    Object.entries(methods).map(([method, op]) => ({ ...op, id: `${method} ${path}`, method: method.toUpperCase(), path, domain: op.tags?.[0] ?? "other" })));

export const jsonSchema = (body?: Body) => body?.content?.["application/json"]?.schema;

export function resolve(contract: Contract, schema: Schema): Schema {
  if (schema.$ref) return resolve(contract, contract.components.schemas[schema.$ref.split("/").pop()!]);
  const real = schema.anyOf?.find((s) => s.type !== "null");
  return real ? { ...resolve(contract, real), default: schema.default } : schema;
}

/** A value of the right shape, built from the schema. It is not real data. */
export function sample(contract: Contract, raw: Schema): unknown {
  const s = resolve(contract, raw);
  const given = s.example ?? s.const ?? s.default ?? s.enum?.[0];
  if (given !== undefined && given !== null && !(Array.isArray(given) && s.items)) return given;
  if (s.properties) return Object.fromEntries(Object.entries(s.properties).map(([k, v]) => [k, sample(contract, v)]));
  if (s.items) return [sample(contract, s.items)];
  if (s.type === "integer" || s.type === "number") return 1;
  if (s.type === "boolean") return true;
  return { uuid: "00000000-0000-0000-0000-000000000000", date: "2027-01-31", email: "name@example.com" }[s.format ?? ""] ?? "string";
}

export function typeName(contract: Contract, raw: Schema): string {
  const s = resolve(contract, raw);
  if (s.enum) return s.enum.map(String).join(" | ");
  if (s.items) return `${typeName(contract, s.items)}[]`;
  return s.format ?? s.type ?? "any";
}
