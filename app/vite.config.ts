import { defineConfig } from 'vite';
import react from '@vitejs/plugin-react';
import { execSync } from 'node:child_process';
import { readFileSync } from 'node:fs';

// 버전 = 큰 숫자.작은 숫자 (예: 3.12)
// - 큰 숫자: package.json 의 version 첫 숫자. 큰 변화(새 기능 묶음)가 있을 때만 올려요
// - 작은 숫자: 큰 숫자를 올린 뒤 앱(app/src) · 데이터베이스(supabase)를 고친 횟수. 저절로 올라가요
function appVersion() {
  const major = String(JSON.parse(readFileSync(new URL('./package.json', import.meta.url), 'utf8')).version).split('.')[0];
  try {
    const git = (c: string) => execSync(`git ${c}`, { cwd: new URL('..', import.meta.url), stdio: ['ignore', 'pipe', 'ignore'] }).toString().trim();
    const since = git(`log -1 --format=%H -G'"version"' -- app/package.json`);
    const minor = since ? git(`rev-list --count --no-merges ${since}..HEAD -- app/src supabase`) : '0';
    return `${major}.${minor}`;
  } catch {
    return major;
  }
}

// 만든 때 (한국 시간): 설정 → 버전에 보여요. 휴대폰에 새 버전이 왔는지 여기서 알 수 있어요
const kst = new Date(Date.now() + 9 * 3600_000);
const BUILT = `${kst.getUTCMonth() + 1}월 ${kst.getUTCDate()}일 ${String(kst.getUTCHours()).padStart(2, '0')}:${String(kst.getUTCMinutes()).padStart(2, '0')}`;

// GitHub Pages: https://<user>.github.io/<repo>/album/ — 상대 경로로 빌드해서 어디에 올려도 동작해요
export default defineConfig({
  base: './',
  define: { __BUILT__: JSON.stringify(BUILT), __VERSION__: JSON.stringify(appVersion()) },
  plugins: [react()],
  build: { outDir: 'dist', sourcemap: false, target: 'es2020' },
  server: { host: true },
});
