#!/usr/bin/env node
/* global console, process */
/* eslint-disable no-console */
/**
 * Verify that every Terraform/OpenTofu module pins provider versions to an
 * exact version string and commits a .terraform.lock.hcl file. This script
 * is intended to run in CI to prevent regressions on F-HC-P4-001.
 */

import { readFileSync, readdirSync, existsSync } from 'fs';
import { join, dirname } from 'path';
import { fileURLToPath } from 'url';

const __dirname = dirname(fileURLToPath(import.meta.url));
const modulesDir = join(__dirname, '..', 'infrastructure', 'terraform', 'modules');

const modules = readdirSync(modulesDir, { withFileTypes: true })
  .filter((entry) => entry.isDirectory())
  .map((entry) => entry.name);

let failures = 0;

for (const module of modules) {
  const mainTfPath = join(modulesDir, module, 'main.tf');
  const lockPath = join(modulesDir, module, '.terraform.lock.hcl');

  if (!existsSync(mainTfPath)) {
    console.log(`SKIP ${module}: no main.tf`);
    continue;
  }

  const content = readFileSync(mainTfPath, 'utf-8');
  const hasProviders = content.includes('required_providers');

  if (!hasProviders) {
    console.log(`OK   ${module}: no providers declared`);
    continue;
  }

  let moduleFailures = 0;

  if (!existsSync(lockPath)) {
    console.error(`FAIL ${module}: missing .terraform.lock.hcl`);
    moduleFailures++;
  }

  // Match version = "..." inside provider blocks.
  // Skip required_version lines (Terraform core constraint, not provider).
  const contentLines = content.split('\n');
  for (const line of contentLines) {
    const match = line.match(/version\s*=\s*"([^"]+)"/);
    if (!match) continue;
    if (line.includes('required_version')) continue;
    const version = match[1];
    if (/^[~>=]/.test(version) || /[~>=]/.test(version)) {
      console.error(
        `FAIL ${module}: provider version is not an exact pin: "${version}"`
      );
      moduleFailures++;
    }
  }

  if (moduleFailures === 0) {
    console.log(`OK   ${module}: providers pinned and lockfile present`);
  } else {
    failures += moduleFailures;
  }
}

if (failures > 0) {
  console.error(`\n${failures} provider-pinning failure(s) found.`);
  process.exit(1);
}

console.log('\nAll Terraform provider versions are exactly pinned and lockfiles are present.');
