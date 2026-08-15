#!/usr/bin/env node
/* global console, process */
/* eslint-disable no-console */
/**
 * Verify that proxmox-vm enforces SHA256 checksum verification for downloaded
 * cloud images. Intended to keep F-HC-P4-002 from regressing.
 */

import { readFileSync } from 'fs';
import { join, dirname } from 'path';
import { fileURLToPath } from 'url';

const __dirname = dirname(fileURLToPath(import.meta.url));
const mainTfPath = join(
  __dirname,
  '..',
  'infrastructure',
  'terraform',
  'modules',
  'proxmox-vm',
  'main.tf'
);

const content = readFileSync(mainTfPath, 'utf-8');
const issues = [];

if (!content.includes('checksum_algorithm')) {
  issues.push('proxmox_download_file is missing checksum_algorithm');
}
if (!/checksum_algorithm\s*=\s*[^"\n]*"sha256"/.test(content)) {
  issues.push('checksum_algorithm is not set to sha256');
}
if (!content.includes('cloud_image_checksums')) {
  issues.push('cloud_image_checksums variable is not referenced');
}

if (issues.length > 0) {
  console.error('FAIL: cloud image checksum verification is incomplete:');
  for (const issue of issues) {
    console.error(`  - ${issue}`);
  }
  process.exit(1);
}

console.log('OK: proxmox-vm verifies cloud images with SHA256 checksums.');
