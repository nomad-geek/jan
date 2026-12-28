#!/usr/bin/env node
// The version a Linux arm64 build carries.
//
// A release tag names its version; the version fields in the tagged source can
// lag behind it, so a tag build takes the version from the tag and writes it
// into the source before building. A build from main keeps the source's own.
//
// Usage:
//   version.mjs check <tag>              exit 1 unless <tag> is buildable
//   version.mjs resolve <tag> <jan-dir>  print the version to build
//   version.mjs stamp <version> <jan-dir>
import { existsSync, readFileSync, realpathSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { fileURLToPath } from 'node:url'

// Semver without build metadata: Cargo and Tauri both parse the result.
const NUM = '(?:0|[1-9][0-9]*)'
const PRE = '(?:0|[1-9][0-9]*|[0-9]*[A-Za-z-][0-9A-Za-z-]*)'
const VERSION_RE = new RegExp(
  `^${NUM}\\.${NUM}\\.${NUM}(?:-${PRE}(?:\\.${PRE})*)?$`
)

const TAURI_CONF = 'src-tauri/tauri.conf.json'
// web-app/package.json is the version Settings shows.
const JSON_FILES = [TAURI_CONF, 'web-app/package.json']
const CARGO_FILE = 'src-tauri/Cargo.toml'
// Its own crate only in releases that no longer bundle the CLI with the app.
const CLI_CARGO_FILE = 'src-tauri/jan-cli/Cargo.toml'

function assertVersion(version, source) {
  if (typeof version !== 'string' || !VERSION_RE.test(version)) {
    throw new Error(`unexpected version ${JSON.stringify(version)} in ${source}`)
  }
  return version
}

/** The version a tag names, or null for main. Throws on anything else. */
export function versionFromTag(tag) {
  if (tag === 'main') return null
  if (tag.startsWith('v') && VERSION_RE.test(tag.slice(1))) return tag.slice(1)
  throw new Error(
    `tag must be vX.Y.Z[-prerelease] or main, got ${JSON.stringify(tag)}`
  )
}

export function resolveVersion(tag, janDir) {
  const version = versionFromTag(tag)
  if (version !== null) return version
  const conf = JSON.parse(readFileSync(join(janDir, TAURI_CONF), 'utf8'))
  return assertVersion(conf.version, TAURI_CONF)
}

/** Replaces `version` in a Cargo.toml's [package] table, and nowhere else. */
export function setCargoVersion(toml, version, name) {
  let table = ''
  let replaced = 0
  const lines = toml.split('\n').map((line) => {
    const header = /^\s*\[+([^\]]+)\]/.exec(line)
    if (header) table = header[1].trim()
    if (table !== 'package' || !/^version\s*=\s*"[^"]*"/.test(line)) return line
    replaced++
    return line.replace(/"[^"]*"/, `"${version}"`)
  })
  if (replaced !== 1) {
    throw new Error(
      `expected one version in the [package] table of ${name}, found ${replaced}`
    )
  }
  return lines.join('\n')
}

/** Writes the version into the checkout; returns the files it changed. */
export function stampVersion(version, janDir) {
  assertVersion(version, 'the arguments')
  const cargoFiles = [CARGO_FILE]
  if (existsSync(join(janDir, CLI_CARGO_FILE))) cargoFiles.push(CLI_CARGO_FILE)

  // Work everything out first, so a file that does not fit leaves none changed.
  const output = new Map()
  for (const file of JSON_FILES) {
    const json = JSON.parse(readFileSync(join(janDir, file), 'utf8'))
    if (typeof json.version !== 'string') {
      throw new Error(`no version field in ${file}`)
    }
    json.version = version
    output.set(file, `${JSON.stringify(json, null, 2)}\n`)
  }
  for (const file of cargoFiles) {
    const toml = readFileSync(join(janDir, file), 'utf8')
    output.set(file, setCargoVersion(toml, version, file))
  }
  for (const [file, text] of output) writeFileSync(join(janDir, file), text)
  return [...output.keys()]
}

function main(args) {
  const [command, value, janDir] = args
  if (command === 'check' && args.length === 2) {
    versionFromTag(value)
  } else if (command === 'resolve' && args.length === 3) {
    console.log(resolveVersion(value, janDir))
  } else if (command === 'stamp' && args.length === 3) {
    for (const file of stampVersion(value, janDir)) {
      console.log(`${file}: version ${value}`)
    }
  } else {
    console.error(
      'usage: version.mjs check <tag> | resolve <tag> <jan-dir> | stamp <version> <jan-dir>'
    )
    return 2
  }
  return 0
}

if (
  process.argv[1] &&
  realpathSync(process.argv[1]) === fileURLToPath(import.meta.url)
) {
  try {
    process.exitCode = main(process.argv.slice(2))
  } catch (error) {
    // The message can quote the input; JSON.stringify above keeps it on one line.
    console.error(`::error::${error.message}`)
    process.exitCode = 1
  }
}
