const assert = require("node:assert/strict");
const { readFileSync } = require("node:fs");
const { join } = require("node:path");
const test = require("node:test");

const fixtures =
  process.env.CODEX_SCHEMA_FIXTURES ??
  join(__dirname, "fixtures", "codex_app_server");

function loadSchema(mode, name) {
  return JSON.parse(readFileSync(join(fixtures, mode, name + ".json"), "utf8"));
}

// Read the simple reference and union shapes emitted by the upstream generator.
function variants(schema, root) {
  if (schema.$ref) {
    const prefix = "#/definitions/";
    assert.ok(schema.$ref.startsWith(prefix), "Expected a local definition");
    return variants(root.definitions[schema.$ref.slice(prefix.length)], root);
  }
  if (schema.allOf?.length === 1) return variants(schema.allOf[0], root);
  const union = schema.anyOf ?? schema.oneOf;
  return union ? union.flatMap((part) => variants(part, root)) : [schema];
}

function requireTypes(shapes, types, label) {
  const actual = new Set(shapes.flatMap((shape) => shape.type));
  assert.deepEqual([...actual].sort(), [...types].sort(), label + " types");
}

function field(parent, root, name, required, ...types) {
  const property = parent.properties?.[name];
  assert.ok(property, name + " must be declared");
  assert.equal(
    (parent.required ?? []).includes(name),
    required,
    name + " required",
  );
  const shapes = variants(property, root);
  requireTypes(shapes, types, name);
  return shapes.find((shape) => [shape.type].flat().includes("object"));
}

function checkBucket(bucket, root) {
  field(bucket, root, "limitId", false, "string", "null");
  field(bucket, root, "limitName", false, "string", "null");
  for (const slot of ["primary", "secondary"]) {
    const window = field(bucket, root, slot, false, "object", "null");
    field(window, root, "resetsAt", false, "integer", "null");
    field(window, root, "usedPercent", true, "integer");
    field(window, root, "windowDurationMins", false, "integer", "null");
  }
}

function checkRateLimits(schema) {
  field(schema, schema, "accountId", false, "string", "null");
  checkBucket(field(schema, schema, "rateLimits", true, "object"), schema);
  const buckets = field(
    schema,
    schema,
    "rateLimitsByLimitId",
    false,
    "object",
    "null",
  );
  const item = variants(buckets.additionalProperties, schema);
  requireTypes(item, ["object"], "rateLimitsByLimitId entries");
  assert.equal(item.length, 1, "Expected one bucket shape");
  checkBucket(item[0], schema);
}

function checkAccount(schema, mode) {
  field(schema, schema, "userId", false, "string", "null");
  field(schema, schema, "account", false, "object", "null");
  const accounts = variants(schema.properties.account, schema).filter(
    (shape) => shape.type === "object",
  );
  const chatgpt = accounts.find((account) =>
    account.properties?.type?.enum?.includes("chatgpt"),
  );
  assert.ok(chatgpt, "Expected the ChatGPT account variant");
  field(chatgpt, schema, "type", true, "string");
  field(chatgpt, schema, "email", true, "string", "null");
  if (mode === "experimental" || schema.properties.workspaceRouting) {
    const routing = field(
      schema,
      schema,
      "workspaceRouting",
      false,
      "object",
      "null",
    );
    field(routing, schema, "chatgptAccountId", true, "string");
  }
}

for (const mode of ["stable", "experimental"]) {
  test(
    mode + " quota and identity fields match the consumed wire contract",
    () => {
      checkRateLimits(loadSchema(mode, "GetAccountRateLimitsResponse"));
      checkAccount(loadSchema(mode, "GetAccountResponse"), mode);
    },
  );
}

test("rejects changed types, optionality and nullability in consumed fields", () => {
  const rates = loadSchema("stable", "GetAccountRateLimitsResponse");
  const window = rates.definitions.RateLimitWindow;
  window.properties.usedPercent.type = "string";
  assert.throws(() => checkRateLimits(rates), /usedPercent types/);
  window.properties.usedPercent.type = "integer";
  window.required = [];
  assert.throws(() => checkRateLimits(rates), /usedPercent required/);
  window.required = ["usedPercent"];
  rates.properties.accountId.type = "string";
  assert.throws(() => checkRateLimits(rates), /accountId types/);

  const account = loadSchema("experimental", "GetAccountResponse");
  account.definitions.WorkspaceRouting.properties.chatgptAccountId.type =
    "integer";
  assert.throws(
    () => checkAccount(account, "experimental"),
    /chatgptAccountId types/,
  );
});

test("allows unrelated additions to both response schemas", () => {
  for (const mode of ["stable", "experimental"]) {
    const rates = loadSchema(mode, "GetAccountRateLimitsResponse");
    const account = loadSchema(mode, "GetAccountResponse");
    rates.properties.futureField = { type: "boolean" };
    rates.definitions.RateLimitWindow.properties.futureField = {
      type: "string",
    };
    account.properties.futureField = { type: "object" };
    checkRateLimits(rates);
    checkAccount(account, mode);
  }
});
