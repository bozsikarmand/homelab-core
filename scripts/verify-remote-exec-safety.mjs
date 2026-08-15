#!/usr/bin/env node
/* global console, process */
/* eslint-disable no-console */
/**
 * Verify that remote-exec inline blocks do not directly interpolate Terraform
 * variables outside of base64encode(). Direct ${var.x} in shell strings is the
 * pattern that F-HC-P2c-003 warns about.
 */

import { readFileSync, readdirSync } from 'fs';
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
  if (!readdirSync(join(modulesDir, module)).includes('main.tf')) continue;
  const content = readFileSync(mainTfPath, 'utf-8');
  if (!content.includes('remote-exec')) continue;

  const lines = content.split('\n');
  let inRemoteExec = false;
  let inInline = false;
  let braceDepth = 0;

  for (let i = 0; i < lines.length; i++) {
    const line = lines[i];
    if (/provisioner\s+"remote-exec"/.test(line)) {
      inRemoteExec = true;
      braceDepth = 0;
      continue;
    }
    if (inRemoteExec) {
      braceDepth += (line.match(/\{/g) || []).length - (line.match(/\}/g) || []).length;
      if (line.includes('inline')) {
        inInline = true;
      }
      if (inInline && /\$\{var\.[a-zA-Z0-9_]+\}/.test(line) && !line.includes('base64encode(')) {
        console.error(
          `FAIL ${module}:${i + 1}: remote-exec inline contains direct variable interpolation: ${line.trim()}`
        );
        failures++;
      }
      if (braceDepth <= 0 && line.includes('}')) {
        inRemoteExec = false;
        inInline = false;
      }
    }
  }
}

if (failures > 0) {
  console.error(`\n${failures} remote-exec safety failure(s) found.`);
  process.exit(1);
}

console.log('OK: no direct ${var.x} interpolation found in remote-exec inline blocks.');
