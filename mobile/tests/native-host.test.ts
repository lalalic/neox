import {readFileSync} from 'node:fs';
import {URL} from 'node:url';
import assert from 'node:assert/strict';
import test from 'node:test';

const source = (path: string) => readFileSync(new URL(path, import.meta.url), 'utf8');

test('the shared Swift host keeps module names used by signed JavaScript bundles', () => {
  const host = source('../../Neox/App/NeoReactHost.swift');
  const entry = source('../index.tsx');
  const modules = [...host.matchAll(/case (jobs|chat|review|connector) = "([^"]+)"/g)]
    .map(([, screen, name]) => [screen, name]);
  assert.deepEqual(modules, [
    ['jobs', 'main'], ['chat', 'NeoChat'], ['review', 'NeoReview'], ['connector', 'NeoConnector'],
  ]);
  assert.match(entry, /registerRootComponent\(JobsScreen\)/);
  const registered = [...entry.matchAll(/AppRegistry\.registerComponent\('([^']+)'/g)]
    .map(([, name]) => name);
  assert.deepEqual(registered.sort(), modules.slice(1).map(([, name]) => name).sort());
});

test('Jobs has no manual QA fallback action but still uses native recovery', () => {
  const jobs = source('../../Neox/App/RelayJobsView.swift');
  assert.doesNotMatch(jobs, /-neo-rn-qa|"qa":|case "fallback":/);
  assert.match(jobs, /NeoReactHost\(screen: \.jobs, props: reactProps, onUnsupported: \{ reactUsingFallback = true \}\)/);
  assert.match(jobs, /else \{\s*nativeJobsList/);
});
