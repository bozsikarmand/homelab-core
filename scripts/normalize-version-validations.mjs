#!/usr/bin/env node
/* global console, process */
/* eslint-disable no-console */
/**
 * Add Terraform validation blocks to *_version variables so that only safe
 * image tag characters can reach provisioner scripts. This mitigates
 * F-HC-P2c-006 (unvalidated container image version variables).
 */

import { readFileSync, readdirSync, writeFileSync } from 'fs';
import { join, dirname } from 'path';
import { fileURLToPath } from 'url';

const __dirname = dirname(fileURLToPath(import.meta.url));
const modulesDir = join(__dirname, '..', 'infrastructure', 'terraform', 'modules');

const versionVariablePattern = /^variable\s+"([a-z_][a-z0-9_]*version)"\s*\{/im;

const modules = readdirSync(modulesDir, { withFileTypes: true })
  .filter((entry) => entry.isDirectory())
  .map((entry) => entry.name);

let changed = 0;

for (const module of modules) {
  const variablesPath = join(modulesDir, module, 'variables.tf');
  if (!readdirSync(join(modulesDir, module)).includes('variables.tf')) continue;

  const original = readFileSync(variablesPath, 'utf-8');
  const lines = original.split('\n');
  let updatedLines = [];
  let i = 0;
  let modified = false;

  while (i < lines.length) {
    const line = lines[i];
    const match = line.match(versionVariablePattern);
    updatedLines.push(line);
    i++;

    if (!match) continue;

    const varName = match[1];
    // Skip if this block already has a validation block.
    let braceDepth = 1;
    const blockStart = updatedLines.length;
    let alreadyValidated = false;

    while (i < lines.length && braceDepth > 0) {
      const inner = lines[i];
      if (inner.trim().startsWith('validation {')) {
        alreadyValidated = true;
      }
      braceDepth += (inner.match(/\{/g) || []).length - (inner.match(/\}/g) || []).length;
      updatedLines.push(inner);
      i++;
    }

    if (alreadyValidated) continue;

    // Insert validation before the closing brace of the variable block.
    const indent = '  ';
    const validationBlock = [
      `${indent}validation {`,
      `${indent}  condition     = var.${varName} == null || var.${varName} == "" || can(regex("^[a-zA-Z0-9_.-]+$", var.${varName}))`,
      `${indent}  error_message = "${varName} must be a valid image version tag (alphanumeric, ., _, -)."`,
      `${indent}}`,
    ];
    updatedLines.splice(updatedLines.length - 1, 0, ...validationBlock);
    modified = true;
  }

  if (modified) {
    writeFileSync(variablesPath, updatedLines.join('\n'));
    console.log(`UPDATED ${module}/variables.tf`);
    changed++;
  } else {
    console.log(`OK      ${module}/variables.tf`);
  }
}

console.log(`\n${changed} file(s) updated.`);
