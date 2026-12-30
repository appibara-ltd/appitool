import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { readAppitoolVersion, versionPlaceholder } from './version.mjs';

const __filename = fileURLToPath(import.meta.url);
const __dirname = path.dirname(__filename);
const docsRoot = path.resolve(__dirname, '..');
const publicDir = path.join(docsRoot, 'public');

// Absolute site URL (custom domain); keep in sync with `base` in .vitepress/config.mts.
const SITE_URL = 'https://appitool.appibara.com';

// Rewrites root-relative Markdown links/images (`](/path)`) to absolute site URLs.
const absolutizeLinks = (md) => md.replace(/\]\(\/(?!\/)/g, `](${SITE_URL}/`);

// CLI version read from Sources/appitool/appitool.swift (single source of truth).
const APPITOOL_VERSION = readAppitoolVersion();

// Replaces VitePress-only version interpolation with the literal version and drops `-vue` fence suffixes
// (e.g. ```text-vue → ```text) so plain-text LLM context contains no Vue syntax.
const resolveVersionPlaceholders = (md) =>
  md
    .split(versionPlaceholder).join(APPITOOL_VERSION)
    .replace(/^(\s*```[\w+-]*?)-vue\b/gm, '$1');

// Keeps docs/package.json "version" aligned with the CLI version.
function syncPackageVersion() {
  const pkgPath = path.join(docsRoot, 'package.json');
  const pkg = JSON.parse(fs.readFileSync(pkgPath, 'utf8'));
  if (pkg.version !== APPITOOL_VERSION) {
    pkg.version = APPITOOL_VERSION;
    fs.writeFileSync(pkgPath, `${JSON.stringify(pkg, null, 2)}\n`, 'utf8');
    console.log(`Synced docs/package.json version to ${APPITOOL_VERSION}`);
  }
}

const sections = [
  {
    title: 'Guide',
    dir: 'guide',
    order: [
      'getting-started.md',
      'configuration.md',
      'flow-architecture.md',
      'code-signing-match.md',
      'compliance-examples.md',
    ],
  },
  {
    title: 'Commands',
    dir: 'commands',
    order: [
      'overview.md',
      'flow.md',
      'build.md',
      'check.md',
      'compliance.md',
      'match.md',
      'apple.md',
      'google.md',
      'firebase.md',
      'inspect.md',
      'prebuilds.md',
      'marketing.md',
      'clean.md',
      'notes.md',
      'kokono.md',
      'slack.md',
      'self-update.md',
      'attestation.md',
      'skills.md',
    ],
  },
  {
    title: 'Attestation Build Type: iOS',
    dir: 'buildtypes/ios',
    order: ['v1.md'],
  },
  {
    title: 'Attestation Build Type: Android',
    dir: 'buildtypes/android',
    order: ['v1.md'],
  },
  {
    title: 'Attestation Type: File',
    dir: 'attestations/file',
    order: ['v1.md'],
  },
];

function stripFrontmatter(raw) {
  const match = raw.match(/^---\r?\n[\s\S]*?\r?\n---\r?\n*/);
  return match ? raw.slice(match[0].length).trim() : raw.trim();
}

function extractTitle(content, fallback) {
  const match = content.match(/^#\s+(.+)$/m);
  return match ? match[1].trim() : fallback;
}

function extractSummary(content) {
  const lines = content.split(/\r?\n/);
  let pastHeading = false;
  for (const line of lines) {
    const trimmed = line.trim();
    if (!pastHeading) {
      if (trimmed.startsWith('# ')) pastHeading = true;
      continue;
    }
    if (
      !trimmed ||
      trimmed.startsWith('#') ||
      trimmed.startsWith('!') ||
      trimmed.startsWith('```') ||
      trimmed.startsWith('|') ||
      trimmed.startsWith(':::') ||
      trimmed.startsWith('>')
    ) {
      continue;
    }
    return trimmed.replace(/`([^`]+)`/g, '$1').replace(/\[([^\]]+)\]\([^)]+\)/g, '$1');
  }
  return '';
}

function listOrderedFiles(dirPath, preferredOrder, exclude = []) {
  if (!fs.existsSync(dirPath)) return [];
  const allMd = fs
    .readdirSync(dirPath)
    .filter((f) => f.endsWith('.md') && !exclude.includes(f))
    .sort();
  const ordered = preferredOrder.filter((f) => allMd.includes(f));
  const remaining = allMd.filter((f) => !ordered.includes(f));
  return [...ordered, ...remaining];
}

function generate() {
  syncPackageVersion();
  fs.mkdirSync(publicDir, { recursive: true });

  const llmsLines = [
    '# appitool',
    '',
    '> A unified CLI utility and release orchestration engine for Apple App Store Connect, Developer Portal, Google Play Console, Firebase App Distribution/Auth, and Fastlane-compatible Match code signing.',
    '',
    `- Current Version: ${APPITOOL_VERSION}`,
    '- Source & Repository: https://github.com/appibara-ltd/appitool',
    `- Documentation: ${SITE_URL}/`,
    `- Full Consolidated Context: [llms-full.txt](${SITE_URL}/llms-full.txt)`,
    '',
  ];

  const fullParts = [
    '# appitool — Complete CLI Documentation',
    '',
    '> Unified CLI utility for Apple App Store Connect and Google Play operations.',
    `> Version: ${APPITOOL_VERSION}`,
    '> Generated automatically from VitePress Markdown documentation.',
    '',
  ];

  for (const section of sections) {
    const dirPath = path.join(docsRoot, section.dir);
    const files = listOrderedFiles(dirPath, section.order, section.exclude);
    if (files.length === 0) continue;

    llmsLines.push(`## ${section.title}`, '');

    for (const file of files) {
      const fullPath = path.join(dirPath, file);
      const raw = fs.readFileSync(fullPath, 'utf8');
      const clean = resolveVersionPlaceholders(stripFrontmatter(raw));
      const slug = file.replace(/\.md$/, '');
      const urlPath = `${SITE_URL}/${section.dir}/${slug}`;
      const title = extractTitle(clean, slug);
      const summary = extractSummary(clean);

      llmsLines.push(`- [${title}](${urlPath})${summary ? `: ${summary}` : ''}`);
      fullParts.push('---', '', `<!-- source: ${section.dir}/${file} -->`, '', absolutizeLinks(clean), '');
    }

    llmsLines.push('');
  }

  llmsLines.push(
    '## AI Context Files',
    '',
    `- [Full Documentation Context](${SITE_URL}/llms-full.txt): Complete single-file Markdown export of all guides and command references.`,
    ''
  );

  fs.writeFileSync(path.join(publicDir, 'llms.txt'), llmsLines.join('\n'), 'utf8');
  fs.writeFileSync(path.join(publicDir, 'llms-full.txt'), fullParts.join('\n'), 'utf8');
  console.log('Generated public/llms.txt and public/llms-full.txt');
}

generate();
