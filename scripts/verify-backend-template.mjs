#!/usr/bin/env node
/* global console, process */
/* eslint-disable no-console */
/**
 * Verify that backend.tf.example files declare remote state encryption and a
 * locking mechanism. This is a gate to keep F-HC-P2d-001/P6-001 from
 * regressing once backend.tf is adopted.
 */

import { readFileSync, existsSync } from 'fs';
import { join, dirname } from 'path';
import { fileURLToPath } from 'url';

const __dirname = dirname(fileURLToPath(import.meta.url));
const environments = ['bootstrap', 'prod'];

let failures = 0;

for (const env of environments) {
  const path = join(__dirname, '..', 'infrastructure', 'terraform', 'environments', env, 'backend.tf.example');
  if (!existsSync(path)) {
    console.error(`FAIL ${env}: backend.tf.example not found`);
    failures++;
    continue;
  }
  const content = readFileSync(path, 'utf-8');
  const checks = [
    { name: 'remote backend declared', test: /backend\s+"s3"/.test(content) },
    { name: 'encryption enabled', test: /encrypt\s*=\s*true/.test(content) },
    { name: 'state locking configured', test: /dynamodb_table\s*=/.test(content) },
  ];

  for (const check of checks) {
    if (!check.test) {
      console.error(`FAIL ${env}: ${check.name}`);
      failures++;
    }
  }
  if (checks.every((c) => c.test)) {
    console.log(`OK   ${env}: backend.tf.example declares encrypted remote backend with locking`);
  }
}

if (failures > 0) {
  console.error(`\n${failures} backend template failure(s) found.`);
  process.exit(1);
}

console.log('\nBackend templates are correctly configured for encrypted remote state with locking.');
