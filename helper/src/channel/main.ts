// `claude-pointer channel`: started by Claude Code as a stdio MCP server.

import { spawn } from "node:child_process";
import { basename } from "node:path";
import { StdioServerTransport } from "@modelcontextprotocol/sdk/server/stdio.js";
import type { Session } from "../../../shared/types";
import { sessionIdFor, socketDir } from "../registry/index";
import { startChannel } from "./index";

export function currentSession(procRoot = "/proc"): Session {
  // The channel server is a direct child of the `claude` process (verified by the T012 spike).
  const projectDir = process.cwd();
  return {
    id: sessionIdFor(process.ppid, procRoot),
    projectDir,
    projectName: basename(projectDir),
    startedAt: new Date().toISOString(),
  };
}

/**
 * `channel [--no-push [--on-comment <command> [args...]]]`
 * (specs/002-no-channel-delivery/contracts/cli.md).
 */
export function parseChannelArgs(args: string[]): { push: boolean; onComment?: string[] } {
  let push = true;
  for (const [i, arg] of args.entries()) {
    if (arg === "--no-push") push = false;
    else if (arg === "--on-comment") {
      const onComment = args.slice(i + 1);
      if (onComment.length === 0) throw new Error("channel: --on-comment needs a command");
      if (push) throw new Error("channel: --on-comment needs --no-push before it");
      return { push, onComment };
    } else throw new Error(`channel: unknown argument ${arg}`);
  }
  return { push };
}

/** Run the `--on-comment` command. A failure is only logged: the comment stays in the inbox. */
function runOnComment([command, ...args]: string[]): void {
  // stdout carries the MCP protocol, so the command must not write to it.
  const child = spawn(command!, args, { stdio: ["ignore", "ignore", "inherit"] });
  child.on("error", (e) => {
    process.stderr.write(`claude-pointer: --on-comment failed: ${e.message}\n`);
  });
}

export async function runChannel(args: string[] = []): Promise<void> {
  const { push, onComment } = parseChannelArgs(args);
  // Install shutdown handlers before the socket exists; a signal during start-up waits for
  // start-up to finish and then removes the socket.
  const starting = startChannel({
    transport: new StdioServerTransport(),
    dir: socketDir(),
    session: currentSession(),
    push,
    onComment: onComment && (() => runOnComment(onComment)),
  });
  let closing = false;
  const shutdown = async () => {
    if (closing) return;
    closing = true;
    try {
      await (await starting).close();
    } finally {
      process.exit(0);
    }
  };
  process.stdin.on("end", shutdown);
  process.stdin.on("close", shutdown);
  process.on("SIGINT", shutdown);
  process.on("SIGTERM", shutdown);
  process.on("SIGHUP", shutdown);
  await starting;
}
