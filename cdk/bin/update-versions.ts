import {
  compareVersions,
  computeInputHash,
  readVersion,
  readVersionsFile,
  versionedFunctions,
  writeVersionsFile,
} from "../lib/versions";

/**
 * Records each function's current VERSION and input hash in
 * lambda/versions.json. Run after bumping a VERSION file:
 *
 *   npm run update-versions
 *
 * Refuses to record changed code under an already-recorded version, so a
 * version number always maps to exactly one set of inputs.
 */

const versions = readVersionsFile();
const errors: string[] = [];
let changed = false;

for (const fn of versionedFunctions()) {
  const version = readVersion(fn);
  const inputHash = computeInputHash(fn);
  const recorded = versions[fn];

  if (recorded?.version === version && recorded.input_hash === inputHash) {
    console.log(`${fn}: ${version} (unchanged)`);
    continue;
  }
  if (recorded?.version === version) {
    errors.push(
      `${fn}: code or dependencies changed, but VERSION is still ${version}. Bump lambda/${fn}/VERSION first.`
    );
    continue;
  }
  if (recorded && compareVersions(version, recorded.version) <= 0) {
    errors.push(
      `${fn}: VERSION ${version} must be greater than the recorded ${recorded.version}.`
    );
    continue;
  }

  versions[fn] = { version, input_hash: inputHash };
  changed = true;
  console.log(`${fn}: ${recorded ? `${recorded.version} -> ` : ""}${version}`);
}

if (errors.length > 0) {
  console.error(errors.join("\n"));
  console.error("lambda/versions.json was not updated.");
  process.exit(1);
}

if (changed) {
  writeVersionsFile(versions);
  console.log("Updated lambda/versions.json");
}
