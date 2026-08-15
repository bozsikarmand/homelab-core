#!/usr/bin/env node
/* global console, process */
/* eslint-disable no-console */
/**
 * Add a required_version constraint to every module's main.tf and declare the
 * hashicorp/null provider where null_resource is used. This is a one-time
 * normalization to make tflint pass on the existing codebase.
 */

import { readFileSync, readdirSync, writeFileSync } from 'fs';
import { join, dirname } from 'path';
import { fileURLToPath } from 'url';

const __dirname = dirname(fileURLToPath(import.meta.url));
const modulesDir = join(__dirname, '..', 'infrastructure', 'terraform', 'modules');

const modules = readdirSync(modulesDir, { withFileTypes: true })
  .filter((entry) => entry.isDirectory())
  .map((entry) => entry.name);

let changed = 0;

function insertAfterLine(lines, targetLine, insertLines) {
  const idx = lines.findIndex((line) => line.trim() === targetLine.trim());
  if (idx === -1) return lines;
  const before = lines.slice(0, idx + 1);
  const after = lines.slice(idx + 1);
  return [...before, ...insertLines, ...after];
}

function hasNullProvider(lines) {
  return lines.some((line) => /null\s*=/.test(line));
}

for (const module of modules) {
  const mainTfPath = join(modulesDir, module, 'main.tf');
  if (!readdirSync(join(modulesDir, module)).includes('main.tf')) {
    console.log(`SKIP ${module}: no main.tf`);
    continue;
  }

  let lines = readFileSync(mainTfPath, 'utf-8').split('\n');
  const original = lines.join('\n');
  const usesNullResource = lines.some((line) => line.includes('resource "null_resource"'));
  const hasTerraformBlock = lines.length > 0 && lines[0].trim() === 'terraform {';

  if (hasTerraformBlock) {
    if (!lines.some((line) => line.trim().startsWith('required_version'))) {
      lines = insertAfterLine(lines, 'terraform {', ['  required_version = ">= 1.5.0"']);
    }

    if (usesNullResource && !hasNullProvider(lines)) {
      const rpIdx = lines.findIndex((line) => line.trim() === 'required_providers {');
      if (rpIdx !== -1) {
        const indent = '    ';
        const insert = [
          `${indent}null = {`,
          `${indent}  source  = "hashicorp/null"`,
          `${indent}  version = "3.3.0"`,
          `${indent}}`,
        ];
        lines = [...lines.slice(0, rpIdx + 1), ...insert, ...lines.slice(rpIdx + 1)];
      } else {
        // Insert required_providers after required_version line.
        const rvIdx = lines.findIndex((line) => line.trim().startsWith('required_version'));
        const indent = '  ';
        const insert = [
          `${indent}required_providers {`,
          `${indent}  null = {`,
          `${indent}    source  = "hashicorp/null"`,
          `${indent}    version = "3.3.0"`,
          `${indent}  }`,
          `${indent}}`,
        ];
        const targetIdx = rvIdx !== -1 ? rvIdx : 0;
        lines = [...lines.slice(0, targetIdx + 1), ...insert, ...lines.slice(targetIdx + 1)];
      }
    }
  } else {
    const block = [
      'terraform {',
      '  required_version = ">= 1.5.0"',
      ...(usesNullResource
        ? [
            '  required_providers {',
            '    null = {',
            '      source  = "hashicorp/null"',
            '      version = "3.3.0"',
            '    }',
            '  }',
          ]
        : []),
      '}',
      '',
    ];
    lines = [...block, ...lines];
  }

  const updated = lines.join('\n');
  if (updated !== original) {
    writeFileSync(mainTfPath, updated);
    console.log(`UPDATED ${module}`);
    changed++;
  } else {
    console.log(`OK      ${module}`);
  }
}

console.log(`\n${changed} file(s) updated.`);
