import { execFileSync } from "child_process";
import * as fs from "fs";
import * as path from "path";

/**
 * Code versioning for StockBot's Lambdas.
 *
 * Each function folder has a VERSION file (semver, bumped by hand), and
 * lambda/versions.json records the input hash (.py files + requirements.lock)
 * that each version was released with. At synth, every function is checked:
 *
 * - Inputs changed but VERSION didn't: fail, so no behavior change ships
 *   under an old version number.
 * - VERSION changed but versions.json wasn't updated: fail, so every
 *   version maps to exactly one set of inputs.
 * - deployed_assets.zip wasn't built from the current inputs: fail, so a
 *   stale zip never ships under the current version number.
 *
 * Set STOCKBOT_SKIP_VERSION_CHECK=1 to turn the first two into warnings for a
 * quick experiment. The function is then stamped "<version>-unversioned" so
 * its reports can be told apart. The stale zip check is never skipped.
 */

const LAMBDA_DIR = path.join(__dirname, "..", "lambda");
const VERSIONS_FILE = path.join(LAMBDA_DIR, "versions.json");
const PACKAGE_SCRIPT = path.join(LAMBDA_DIR, "package_for_lambda.sh");
const SKIP_ENV_VAR = "STOCKBOT_SKIP_VERSION_CHECK";
const SEMVER = /^(\d+)\.(\d+)\.(\d+)$/;

export interface VersionRecord {
  version: string;
  input_hash: string;
}

export type VersionsFile = Record<string, VersionRecord>;

/** Function folders that are versioned, i.e. contain a VERSION file. */
export function versionedFunctions(): string[] {
  return fs
    .readdirSync(LAMBDA_DIR, { withFileTypes: true })
    .filter((entry) => entry.isDirectory())
    .map((entry) => entry.name)
    .filter((name) => fs.existsSync(path.join(LAMBDA_DIR, name, "VERSION")))
    .sort();
}

export function readVersion(fn: string): string {
  const version = fs
    .readFileSync(path.join(LAMBDA_DIR, fn, "VERSION"), "utf8")
    .trim();
  if (!SEMVER.test(version)) {
    throw new Error(
      `lambda/${fn}/VERSION must be MAJOR.MINOR.PATCH, got "${version}"`
    );
  }
  return version;
}

export function computeInputHash(fn: string): string {
  return execFileSync("bash", [PACKAGE_SCRIPT, "--hash", fn], {
    encoding: "utf8",
  }).trim();
}

export function readVersionsFile(): VersionsFile {
  if (!fs.existsSync(VERSIONS_FILE)) {
    return {};
  }
  return JSON.parse(fs.readFileSync(VERSIONS_FILE, "utf8"));
}

export function writeVersionsFile(versions: VersionsFile): void {
  fs.writeFileSync(VERSIONS_FILE, JSON.stringify(versions, null, 2) + "\n");
}

/** Negative if a < b, zero if equal, positive if a > b. */
export function compareVersions(a: string, b: string): number {
  const pa = a.match(SEMVER)!.slice(1).map(Number);
  const pb = b.match(SEMVER)!.slice(1).map(Number);
  for (let i = 0; i < 3; i++) {
    if (pa[i] !== pb[i]) {
      return pa[i] - pb[i];
    }
  }
  return 0;
}

function readBuiltInputHash(fn: string): string | undefined {
  const buildInfo = path.join(LAMBDA_DIR, fn, "deployed_assets.build.json");
  if (!fs.existsSync(buildInfo)) {
    return undefined;
  }
  return JSON.parse(fs.readFileSync(buildInfo, "utf8")).input_hash;
}

/**
 * Checks a function's version, zip and inputs, and returns the version to
 * stamp on it. Throws with instructions if anything is out of sync.
 */
export function resolveCodeVersion(fn: string): string {
  const version = readVersion(fn);
  const inputHash = computeInputHash(fn);

  if (readBuiltInputHash(fn) !== inputHash) {
    throw new Error(
      `lambda/${fn}/deployed_assets.zip was not built from the current code.\n` +
        `Rebuild it: cdk/lambda/package_for_lambda.sh ${fn}`
    );
  }

  const recorded = readVersionsFile()[fn];
  let problem = "";
  if (!recorded) {
    problem =
      `${fn} has no entry in lambda/versions.json.\n` +
      `Record it: npm run update-versions`;
  } else if (recorded.version !== version) {
    problem =
      `lambda/${fn}/VERSION is ${version}, but lambda/versions.json records ${recorded.version}.\n` +
      `Record the new version: npm run update-versions`;
  } else if (recorded.input_hash !== inputHash) {
    problem =
      `${fn} code or dependencies changed since ${version} was recorded.\n` +
      `Bump lambda/${fn}/VERSION, then run: npm run update-versions`;
  }

  if (!problem) {
    return version;
  }
  if (process.env[SKIP_ENV_VAR] === "1") {
    console.warn(`WARNING (${SKIP_ENV_VAR}=1): ${problem}`);
    return `${version}-unversioned`;
  }
  throw new Error(problem);
}
