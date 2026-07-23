#!/usr/bin/env node

import { readFile, writeFile } from 'node:fs/promises';
import { resolve } from 'node:path';

const settingsPath = resolve(
  process.cwd(),
  'node_modules/@react-native/gradle-plugin/settings.gradle.kts',
);
const oldDeclaration =
  'id("org.gradle.toolchains.foojay-resolver-convention").version("0.5.0")';
const supportedDeclaration =
  'id("org.gradle.toolchains.foojay-resolver-convention").version("1.0.0")';

const source = await readFile(settingsPath, 'utf8');
if (source.includes(supportedDeclaration)) {
  process.exit(0);
}
if (!source.includes(oldDeclaration)) {
  throw new Error(
    'React Native Gradle plugin layout changed; review the Foojay compatibility patch.',
  );
}

await writeFile(
  settingsPath,
  source.replace(oldDeclaration, supportedDeclaration),
  'utf8',
);
