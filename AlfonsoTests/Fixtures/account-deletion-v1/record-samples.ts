export type WireSample = { name: string; [field: string]: unknown };

type RecordingContext = {
  testPath?: string;
  snapshotState?: { environment: {
    resolveRawPath(testPath: string, path: string): Promise<string>;
    readSnapshotFile(path: string): Promise<string | null>;
    saveSnapshotFile(path: string, contents: string): Promise<void>;
  } };
};

export async function httpReply(response: Response) {
  const headers = Object.fromEntries(["content-type", "location", "retry-after"].flatMap(name => {
    const value = response.headers.get(name);
    return value === null ? [] : [[name, value]];
  }));
  return { status: response.status, headers, body: await response.text() };
}

export async function checkSamples({ snapshotState, testPath }: RecordingContext, worker: string, cases: WireSample[]): Promise<void> {
  if (!snapshotState || !testPath) throw new Error("Vitest snapshot I/O unavailable");
  const io = snapshotState.environment;
  const directory = "../../../test-vectors/account-deletion";
  const file = `${worker}.json`;
  const path = await io.resolveRawPath(testPath, `${directory}/${file}`);
  const actual = `${JSON.stringify({ cases }, null, 2)}\n`;

  const meta: ImportMeta & { env?: { VITE_RECORD_ACCOUNT_DELETION_SAMPLES?: string } } = import.meta;
  if (meta.env?.VITE_RECORD_ACCOUNT_DELETION_SAMPLES === "1") {
    // The build server can return a new file, but cannot overwrite its checkout.
    await io.saveSnapshotFile(await io.resolveRawPath(testPath, `${directory}/${file}.recorded`), actual);
    return;
  }

  // Compare raw text, not parsed JSON or a matcher that normalizes line endings.
  if (await io.readSnapshotFile(path) !== actual) throw new Error(`Recorded bytes differ from ${file}`);
  const digest = new Uint8Array(await crypto.subtle.digest("SHA-256", new TextEncoder().encode(actual)));
  const hex = Array.from(digest, byte => byte.toString(16).padStart(2, "0")).join("");
  const sumsPath = await io.resolveRawPath(testPath, `${directory}/SHA256SUMS`);
  if (!(await io.readSnapshotFile(sumsPath))?.split("\n").includes(`${hex}  ${file}`)) {
    throw new Error(`SHA256SUMS does not contain ${hex}  ${file}`);
  }
}
