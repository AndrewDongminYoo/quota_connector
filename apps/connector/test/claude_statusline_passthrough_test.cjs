const assert = require("node:assert/strict");
const fs = require("node:fs");
const os = require("node:os");
const path = require("node:path");
const { performance } = require("node:perf_hooks");
const { afterEach, test } = require("node:test");
const { spawn } = require("node:child_process");

const adapterPath = path.resolve(
  __dirname,
  "../bin/claude_statusline_passthrough.cjs",
);
const temporaryDirectories = [];

afterEach(() => {
  for (const directory of temporaryDirectories.splice(0)) {
    fs.rmSync(directory, { force: true, recursive: true });
  }
});

test("passes the original input through while sending only quota fields", async () => {
  const temporaryDirectory = makeTemporaryDirectory();
  fs.writeFileSync(
    path.join(temporaryDirectory, ".claude.json"),
    JSON.stringify({
      oauthAccount: {
        accountUuid: "fake-id",
        organizationUuid: "fake-org",
        emailAddress: "private",
      },
    }),
  );
  const capturePath = path.join(temporaryDirectory, "capture.json");
  const connectorPath = createCapturingConnector(temporaryDirectory);
  const databasePath = path.join(temporaryDirectory, "quota.sqlite");
  const input = `${JSON.stringify({
    session_id: "raw-session-id",
    prompt: "must not reach the connector",
    workspace: { current_dir: "/private/project" },
    rate_limits: {
      five_hour: {
        used_percentage: 72.5,
        resets_at: "2026-08-27T05:00:00Z",
        extra: "must not reach the connector",
      },
      seven_day: {
        used_percentage: 43,
        resets_at: "2026-09-01T00:00:00Z",
      },
    },
  })}\n`;

  const result = await runAdapter({
    arguments: [
      "--connector",
      connectorPath,
      "--database",
      databasePath,
      "--observed-at",
      "2026-08-27T01:23:45Z",
    ],
    environment: {
      CLAUDE_CONFIG_DIR: temporaryDirectory,
      QUOTA_CONNECTOR_TEST_CAPTURE: capturePath,
    },
    input,
  });

  assert.equal(result.exitCode, 0);
  assert.equal(result.stdout, input);
  assert.equal(result.stderr, "");
  const capture = JSON.parse(fs.readFileSync(capturePath, "utf8"));
  assert.deepEqual(capture.arguments, [
    "ingest-claude-statusline",
    "--database",
    databasePath,
    "--observed-at",
    "2026-08-27T01:23:45Z",
  ]);
  assert.deepEqual(JSON.parse(capture.standardInput), {
    account_uuid: "fake-id",
    organization_uuid: "fake-org",
    session_id: "raw-session-id",
    rate_limits: {
      five_hour: {
        used_percentage: 72.5,
        resets_at: "2026-08-27T05:00:00Z",
      },
      seven_day: {
        used_percentage: 43,
        resets_at: "2026-09-01T00:00:00Z",
      },
    },
  });
});

test("keeps the status-line input available when the connector is missing", async () => {
  const temporaryDirectory = makeTemporaryDirectory();
  const input = '{"session_id":"session","rate_limits":{}}\n';

  const result = await runAdapter({
    arguments: [
      "--connector",
      path.join(temporaryDirectory, "missing-connector"),
      "--database",
      path.join(temporaryDirectory, "quota.sqlite"),
    ],
    input,
  });

  assert.equal(result.exitCode, 0);
  assert.equal(result.stdout, input);
  assert.equal(result.stderr, "");
});

test("passes malformed JSON through without invoking the connector", async () => {
  const temporaryDirectory = makeTemporaryDirectory();
  const capturePath = path.join(temporaryDirectory, "capture.json");
  const connectorPath = createCapturingConnector(temporaryDirectory);
  const input = "{\n";

  const result = await runAdapter({
    arguments: [
      "--connector",
      connectorPath,
      "--database",
      path.join(temporaryDirectory, "quota.sqlite"),
    ],
    environment: { QUOTA_CONNECTOR_TEST_CAPTURE: capturePath },
    input,
  });

  assert.equal(result.exitCode, 0);
  assert.equal(result.stdout, input);
  assert.equal(result.stderr, "");
  assert.equal(fs.existsSync(capturePath), false);
});

test("keeps the status-line input available after the connector times out", async () => {
  const temporaryDirectory = makeTemporaryDirectory();
  const markerPath = path.join(temporaryDirectory, "started");
  const connectorPath = createHangingConnector(temporaryDirectory);
  const input = '{"session_id":"session","rate_limits":{}}\n';

  const startedAt = performance.now();
  const result = await runAdapter({
    arguments: [
      "--connector",
      connectorPath,
      "--database",
      path.join(temporaryDirectory, "quota.sqlite"),
      "--timeout-ms",
      "100",
    ],
    environment: { QUOTA_CONNECTOR_TEST_MARKER: markerPath },
    input,
  });
  const elapsedMs = performance.now() - startedAt;

  assert.equal(fs.existsSync(markerPath), true);
  assert.equal(result.exitCode, 0);
  assert.equal(result.stdout, input);
  assert.equal(result.stderr, "");
  assert.ok(elapsedMs < 500, `adapter took ${elapsedMs}ms`);
});

function makeTemporaryDirectory() {
  const directory = fs.mkdtempSync(
    path.join(os.tmpdir(), "quota-statusline-adapter-test-"),
  );
  temporaryDirectories.push(directory);
  return directory;
}

function createCapturingConnector(directory) {
  const connectorPath = path.join(directory, "capture_connector.cjs");
  fs.writeFileSync(
    connectorPath,
    `#!/usr/bin/env node
const fs = require("node:fs");
let input = "";
process.stdin.setEncoding("utf8");
process.stdin.on("data", (chunk) => (input += chunk));
process.stdin.on("end", () => {
  fs.writeFileSync(
    process.env.QUOTA_CONNECTOR_TEST_CAPTURE,
    JSON.stringify({ arguments: process.argv.slice(2), standardInput: input }),
  );
});
`,
  );
  fs.chmodSync(connectorPath, 0o700);
  return connectorPath;
}

function createHangingConnector(directory) {
  const connectorPath = path.join(directory, "hanging_connector.cjs");
  fs.writeFileSync(
    connectorPath,
    `#!/usr/bin/env node
const fs = require("node:fs");
fs.writeFileSync(process.env.QUOTA_CONNECTOR_TEST_MARKER, "started");
setTimeout(() => {}, 1000);
`,
  );
  fs.chmodSync(connectorPath, 0o700);
  return connectorPath;
}

async function runAdapter({ arguments: args, environment = {}, input }) {
  const child = spawn(process.execPath, [adapterPath, ...args], {
    env: { ...process.env, ...environment },
    stdio: ["pipe", "pipe", "pipe"],
  });
  child.stdin.end(input);

  const stdout = readStream(child.stdout);
  const stderr = readStream(child.stderr);
  const exitCode = await new Promise((resolve, reject) => {
    child.once("error", reject);
    child.once("exit", resolve);
  });

  return {
    exitCode,
    stdout: await stdout,
    stderr: await stderr,
  };
}

async function readStream(stream) {
  let output = "";
  stream.setEncoding("utf8");
  for await (const chunk of stream) {
    output += chunk;
  }
  return output;
}
