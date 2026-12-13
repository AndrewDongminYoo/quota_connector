#!/usr/bin/env node

const fs = require("node:fs");
const path = require("node:path");
const { spawnSync } = require("node:child_process");

let rawInput = "";
process.stdin.setEncoding("utf8");
process.stdin.on("data", (chunk) => (rawInput += chunk));
process.stdin.on("end", () => {
  try {
    ingestQuotaSnapshot(JSON.parse(rawInput), process.argv.slice(2));
  } catch (_) {
    // The status-line renderer must receive its original input on every error.
  } finally {
    process.stdout.write(rawInput);
  }
});

function ingestQuotaSnapshot(event, arguments) {
  const options = parseArguments(arguments);
  if (!event || typeof event !== "object" || Array.isArray(event)) return;
  if (typeof event.session_id !== "string" || event.session_id.length === 0)
    return;

  spawnSync(
    options.connectorPath,
    [
      "ingest-claude-statusline",
      "--database",
      options.databasePath,
      "--observed-at",
      options.observedAt,
    ],
    {
      input: JSON.stringify(minimalSnapshot(event)),
      stdio: ["pipe", "ignore", "ignore"],
      timeout: options.timeoutMs,
    },
  );
}

function parseArguments(arguments) {
  let connectorPath;
  let databasePath;
  let observedAt = new Date().toISOString();
  let timeoutMs = 250;

  for (let index = 0; index < arguments.length; index += 1) {
    const argument = arguments[index];
    if (argument === "--connector") {
      connectorPath = arguments[++index];
    } else if (argument === "--database") {
      databasePath = arguments[++index];
    } else if (argument === "--observed-at") {
      observedAt = arguments[++index];
    } else if (argument === "--timeout-ms") {
      timeoutMs = Number(arguments[++index]);
    } else {
      throw new Error("Unsupported adapter argument.");
    }
  }

  if (!connectorPath || !databasePath || !observedAt) {
    throw new Error("Connector, database, and observation paths are required.");
  }
  if (!Number.isInteger(timeoutMs) || timeoutMs <= 0) {
    throw new Error("The connector timeout must be a positive integer.");
  }

  return { connectorPath, databasePath, observedAt, timeoutMs };
}

function minimalSnapshot(event) {
  const snapshot = { session_id: event.session_id };
  try {
    const config = process.env.CLAUDE_CONFIG_DIR || process.env.HOME;
    const file = path.join(config, ".claude.json");
    const account = JSON.parse(fs.readFileSync(file, "utf8")).oauthAccount;
    if (
      typeof account?.accountUuid === "string" &&
      typeof account.organizationUuid === "string"
    ) {
      snapshot.account_uuid = account.accountUuid;
      snapshot.organization_uuid = account.organizationUuid;
    }
  } catch {
    // Missing login metadata leaves the observation unassigned.
  }
  const rateLimits = {};
  const fiveHour = minimalWindow(event.rate_limits?.five_hour);
  const sevenDay = minimalWindow(event.rate_limits?.seven_day);
  if (fiveHour) rateLimits.five_hour = fiveHour;
  if (sevenDay) rateLimits.seven_day = sevenDay;
  if (Object.keys(rateLimits).length > 0) snapshot.rate_limits = rateLimits;
  return snapshot;
}

function minimalWindow(window) {
  if (!window || typeof window !== "object" || Array.isArray(window)) {
    return undefined;
  }

  const normalized = {};
  if (Object.hasOwn(window, "used_percentage")) {
    normalized.used_percentage = window.used_percentage;
  }
  if (Object.hasOwn(window, "resets_at")) {
    normalized.resets_at = window.resets_at;
  }
  return normalized;
}
