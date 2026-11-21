#!/usr/bin/env node
/**
 * Portable AI handoff helper.
 *
 * Commands:
 *   update    Refresh the auto-generated facts in docs/HANDOFF.md.
 *   pack      Build docs/CONTEXT.md (docs + git state + tree) for another AI.
 *   check     Verify the handoff files and their freshness.
 *   session   Append a new session-log entry template.
 *
 * This file is self-contained and is copied into each repository by the
 * ai-handoff installer. It never reads data/, secrets, .env files or tokens.
 */

import fs from "node:fs";
import path from "node:path";
import os from "node:os";
import { execFileSync } from "node:child_process";
import { fileURLToPath } from "node:url";

const ROOT = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "..");
const DOCS = path.join(ROOT, "docs");
const HANDOFF = path.join(DOCS, "HANDOFF.md");
const SESSIONS = path.join(DOCS, "SESSIONS.md");
const DECISIONS = path.join(DOCS, "DECISIONS.md");
const CONTEXT = path.join(DOCS, "CONTEXT.md");
const AUTO_START = "<!-- AI-HANDOFF:AUTO:START -->";
const AUTO_END = "<!-- AI-HANDOFF:AUTO:END -->";

const SKIP_DIRS = new Set([
  ".git",
  "node_modules",
  "dist",
  "build",
  ".build",
  "target",
  "DerivedData",
  "data",
  "coverage",
  ".next",
  ".venv",
  "venv",
  "__pycache__",
]);

function read(file) {
  try {
    return fs.readFileSync(file, "utf8");
  } catch {
    return "";
  }
}

function write(file, text) {
  fs.mkdirSync(path.dirname(file), { recursive: true });
  fs.writeFileSync(file, text);
}

function git(args) {
  try {
    return execFileSync("git", args, {
      cwd: ROOT,
      encoding: "utf8",
      stdio: ["ignore", "pipe", "ignore"],
    }).trim();
  } catch {
    return "";
  }
}

function sh(cmd, args) {
  try {
    return execFileSync(cmd, args, {
      cwd: ROOT,
      encoding: "utf8",
      stdio: ["ignore", "pipe", "ignore"],
    }).trim();
  } catch {
    return "";
  }
}

function exists(...parts) {
  return fs.existsSync(path.join(ROOT, ...parts));
}

function projectName() {
  if (exists("package.json")) {
    try {
      const pkg = JSON.parse(read(path.join(ROOT, "package.json")));
      if (typeof pkg.name === "string" && pkg.name.trim()) return pkg.name.trim();
    } catch {
      /* ignore */
    }
  }
  const readme = read(path.join(ROOT, "README.md"));
  const heading = readme.match(/^#\s+(.+)$/m);
  if (heading) return heading[1].trim();
  return path.basename(ROOT);
}

function detectStack() {
  const stack = [];
  if (exists("package.json")) stack.push("Node/JavaScript");
  if (exists("pnpm-workspace.yaml")) stack.push("pnpm workspace");
  if (exists("Package.swift") || exists("app/Package.swift")) stack.push("Swift Package");
  if (exists("Cargo.toml")) stack.push("Rust/Cargo");
  if (exists("pyproject.toml")) stack.push("Python");
  if (exists("go.mod")) stack.push("Go");
  if (exists("build.sh")) stack.push("build.sh");
  if (exists("Makefile")) stack.push("Make");
  return stack.length > 0 ? stack.join(", ") : "unknown";
}

function detectCommands() {
  const commands = [];
  if (exists("package.json")) {
    try {
      const pkg = JSON.parse(read(path.join(ROOT, "package.json")));
      const scripts = pkg.scripts && typeof pkg.scripts === "object" ? pkg.scripts : {};
      for (const name of ["install", "build", "typecheck", "test", "lint", "dev"]) {
        if (typeof scripts[name] === "string") {
          commands.push(`${name}: ${name === "install" ? "pnpm install" : `pnpm ${name}`}`);
        }
      }
      if (exists("pnpm-lock.yaml") && !commands.some((c) => c.startsWith("install:"))) {
        commands.push("install: pnpm install");
      }
    } catch {
      /* ignore */
    }
  }
  if (exists("build.sh")) commands.push("build: ./build.sh");
  if (exists("Makefile")) commands.push("build: make");
  if (exists("Package.swift")) {
    commands.push("build: swift build");
    commands.push("test: swift test");
  } else if (exists("app/Package.swift")) {
    commands.push("build: swift build --package-path app");
    commands.push("test: swift test --package-path app");
  }
  if (exists("Cargo.toml")) {
    commands.push("build: cargo build");
    commands.push("test: cargo test");
  }
  return commands.length > 0 ? commands : ["(no commands detected)"];
}

function listTree(dir = ROOT, depth = 0, prefix = "") {
  if (depth > 1) return [];
  let entries;
  try {
    entries = fs.readdirSync(dir, { withFileTypes: true });
  } catch {
    return [];
  }
  const visible = entries
    .filter((entry) => !entry.name.startsWith(".") || entry.name === ".github")
    .filter((entry) => !SKIP_DIRS.has(entry.name))
    .filter((entry) => entry.name !== "CONTEXT.md")
    .sort((a, b) => Number(b.isDirectory()) - Number(a.isDirectory()) || a.name.localeCompare(b.name));
  const lines = [];
  for (const entry of visible.slice(0, 40)) {
    lines.push(`${prefix}${entry.name}${entry.isDirectory() ? "/" : ""}`);
    if (entry.isDirectory()) lines.push(...listTree(path.join(dir, entry.name), depth + 1, `${prefix}  `));
  }
  return lines;
}

function statusLines() {
  const raw = git(["status", "--porcelain"]);
  if (!raw) return { count: 0, text: "clean" };
  const lines = raw.split("\n").filter(Boolean);
  const shown = lines.slice(0, 8).map((line) => line.replace(/\s+/g, " "));
  return {
    count: lines.length,
    text: [`${lines.length} changed path(s)`, ...shown.map((line) => `- ${line}`)].join("\n"),
  };
}

function autoBlock() {
  const status = statusLines();
  const remote = git(["remote", "get-url", "origin"]) || "(no remote)";
  const branch = git(["branch", "--show-current"]) || "(detached)";
  const head = git(["log", "-1", "--pretty=format:%h %s"]) || "(no commits)";
  const commits = git(["log", "-8", "--pretty=format:%h %s"]) || "(no commits)";
  const home = os.homedir();
  const shownRoot = ROOT.startsWith(home) ? `~${ROOT.slice(home.length)}` : ROOT;
  const stamp = new Date().toISOString();
  return [
    AUTO_START,
    `_Generated by \`node scripts/handoff.mjs update\` on ${stamp}._`,
    "",
    "| Field | Value |",
    "| --- | --- |",
    `| Project | ${projectName().replace(/\|/g, "\\|")} |`,
    `| Repo | \`${shownRoot}\` |`,
    `| Remote | \`${remote.replace(/\|/g, "\\|")}\` |`,
    `| Branch | \`${branch}\` |`,
    `| HEAD | \`${head.replace(/\|/g, "\\|")}\` |`,
    `| Working tree | ${status.count === 0 ? "clean" : `${status.count} changed path(s)`} |`,
    `| Stack | ${detectStack()} |`,
    "",
    "**Commands**",
    "",
    "```text",
    ...detectCommands(),
    "```",
    "",
    "**Recent commits**",
    "",
    "```text",
    commits,
    "```",
    "",
    "**Top-level layout**",
    "",
    "```text",
    ...listTree(),
    "```",
    "",
    AUTO_END,
  ].join("\n");
}

function update() {
  const original = read(HANDOFF);
  if (!original) {
    console.error(`missing ${path.relative(ROOT, HANDOFF)}; run the installer first`);
    process.exitCode = 1;
    return;
  }
  if (!original.includes(AUTO_START) || !original.includes(AUTO_END)) {
    console.error(`missing auto markers in ${path.relative(ROOT, HANDOFF)}`);
    process.exitCode = 1;
    return;
  }
  const next = original.replace(
    /<!-- AI-HANDOFF:AUTO:START -->[\s\S]*?<!-- AI-HANDOFF:AUTO:END -->/,
    autoBlock(),
  );
  write(HANDOFF, next);
  console.log(`updated ${path.relative(ROOT, HANDOFF)}`);
}

function clip(text, limit = 40000) {
  if (text.length <= limit) return text;
  return `${text.slice(0, limit)}\n\n[... truncated at ${limit} characters ...]\n`;
}

function pack(stdout = false) {
  const home = os.homedir();
  const redact = (text) => text.split(home).join("~");
  const sections = [
    `# AI Context Pack — ${projectName()}`,
    "",
    `Generated: ${new Date().toISOString()}`,
    "",
    "Attach this file to another AI assistant together with the repository. It contains the",
    "handoff state, instructions, docs and git facts. It intentionally excludes data, secrets,",
    "tokens, .env files and build output.",
    "",
  ];

  const docs = [
    ["AGENTS.md", path.join(ROOT, "AGENTS.md")],
    ["CLAUDE.md", path.join(ROOT, "CLAUDE.md")],
    ["README.md", path.join(ROOT, "README.md")],
    ["STATUS.md", path.join(ROOT, "STATUS.md")],
    ["docs/REQUIREMENTS.md", path.join(DOCS, "REQUIREMENTS.md")],
    ["docs/DEBUGGING.md", path.join(DOCS, "DEBUGGING.md")],
    ["docs/HANDOFF.md", HANDOFF],
    ["docs/DECISIONS.md", DECISIONS],
    ["docs/SESSIONS.md", SESSIONS],
  ];
  for (const [label, file] of docs) {
    const text = read(file);
    if (!text) continue;
    sections.push(`## ${label}`, "", "```md", clip(redact(text)), "```", "");
  }

  sections.push(
    "## Git state",
    "",
    "```text",
    redact(git(["status", "--short"]) || "clean"),
    "",
    redact(git(["log", "-15", "--pretty=format:%h %ad %s", "--date=short"]) || "(no commits)"),
    "```",
    "",
    "## File tree",
    "",
    "```text",
    ...listTree(),
    "```",
    "",
    "## Do not send",
    "",
    "- `data/`, SQLite, downloaded PDFs, logs",
    "- `secrets.json`, `.env`, tokens, API keys",
    "- raw chat transcripts unless redacted",
    "",
  );

  const output = sections.join("\n");
  if (stdout) {
    process.stdout.write(output);
    return;
  }
  write(CONTEXT, output);
  const kb = (Buffer.byteLength(output) / 1024).toFixed(1);
  console.log(`wrote ${path.relative(ROOT, CONTEXT)} (${kb} KB, ~${Math.round(output.length / 4)} tokens)`);
}

function check() {
  const required = ["AGENTS.md", "CLAUDE.md", "docs/REQUIREMENTS.md", "docs/HANDOFF.md", "docs/SESSIONS.md", "docs/DECISIONS.md", "scripts/handoff.mjs"];
  const missing = required.filter((file) => !fs.existsSync(path.join(ROOT, file)));
  const handoff = read(HANDOFF);
  const problems = [];
  const warnings = [];
  if (missing.length > 0) problems.push(`missing: ${missing.join(", ")}`);
  if (handoff && (!handoff.includes(AUTO_START) || !handoff.includes(AUTO_END))) {
    problems.push("docs/HANDOFF.md has no auto markers");
  }
  try {
    const ageDays = (Date.now() - fs.statSync(HANDOFF).mtimeMs) / 86_400_000;
    if (ageDays > 30) warnings.push(`docs/HANDOFF.md is ${Math.floor(ageDays)} days old`);
  } catch {
    /* missing already reported */
  }
  const sessions = read(SESSIONS);
  if (sessions && !/^##\s+/m.test(sessions)) warnings.push("docs/SESSIONS.md has no session entries yet");
  for (const message of warnings) console.warn(`warning: ${message}`);
  if (problems.length > 0) {
    for (const message of problems) console.error(`error: ${message}`);
    process.exitCode = 1;
    return;
  }
  console.log(`OK ${projectName()} — handoff files present${warnings.length ? ` (${warnings.length} warning(s))` : ""}`);
}

function session(title = "") {
  const date = new Date().toISOString().slice(0, 10);
  const heading = title.trim() ? ` — ${title.trim()}` : "";
  const entry = [
    "",
    `## ${date}${heading}`,
    "",
    "- **Asked:** ",
    "- **Done:** ",
    "- **Decisions:** ",
    "- **Verified:** ",
    "- **Next:** ",
    "",
  ].join("\n");
  const current = read(SESSIONS) || "# Session log\n";
  write(SESSIONS, `${current.replace(/\s*$/, "")}\n${entry}`);
  console.log(`appended session entry to ${path.relative(ROOT, SESSIONS)}; fill it in before handing off`);
}

const command = process.argv[2] ?? "update";
if (command === "update") update();
else if (command === "pack") pack(process.argv.includes("--stdout"));
else if (command === "check") check();
else if (command === "session") session(process.argv.slice(3).join(" "));
else {
  console.log("usage: node scripts/handoff.mjs <update|pack [--stdout]|check|session [title]>");
  process.exitCode = 1;
}
