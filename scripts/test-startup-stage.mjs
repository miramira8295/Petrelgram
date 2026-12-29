import assert from 'node:assert/strict';
import fs from 'node:fs';
import { createRequire } from 'node:module';
import path from 'node:path';
import vm from 'node:vm';

const require = createRequire(import.meta.url);
const tsModulePath = process.env.TYPESCRIPT_MODULE || 'typescript';
const ts = require(tsModulePath);

const root = process.cwd();
const startupStageSrc = fs.readFileSync(
  path.join(root, 'entry/src/main/ets/util/startupStage.ets'),
  'utf8'
);
const indexSrc = fs.readFileSync(
  path.join(root, 'entry/src/main/ets/pages/Index.ets'),
  'utf8'
);

const AuthStage = {
  Init: 'Init',
  WaitPhone: 'WaitPhone',
  WaitQrCode: 'WaitQrCode',
  WaitCode: 'WaitCode',
  WaitPassword: 'WaitPassword',
  WaitRegistration: 'WaitRegistration',
  Ready: 'Ready',
  LoggedOut: 'LoggedOut'
};

const { outputText } = ts.transpileModule(startupStageSrc, {
  compilerOptions: {
    module: ts.ModuleKind.CommonJS,
    target: ts.ScriptTarget.ES2020
  }
});

const mod = { exports: {} };
const sandbox = {
  module: mod,
  exports: mod.exports,
  require: (specifier) => {
    if (specifier === '../tdkit/AuthService') {
      return { AuthStage };
    }
    throw new Error(`Unexpected import: ${specifier}`);
  }
};
vm.runInNewContext(outputText, sandbox, { filename: 'startupStage.ets' });

const {
  isStartupStage,
  indexRootTopPadding,
  backToAccountTopPadding
} = mod.exports;

// 1. isStartupStage 基础行为
assert.equal(isStartupStage(AuthStage.Init, false), true);
assert.equal(isStartupStage(AuthStage.Init, true), false);
assert.equal(isStartupStage(AuthStage.Ready, false), false);
assert.equal(isStartupStage(AuthStage.Ready, true), false);
assert.equal(isStartupStage(AuthStage.WaitPhone, true), false);

// 2. Init + !switching（切换账号重建 client 后的过渡期）
assert.equal(indexRootTopPadding(AuthStage.Init, false, 39), 0);
assert.equal(backToAccountTopPadding(AuthStage.Init, false, 39), 45);
assert.equal(backToAccountTopPadding(AuthStage.Init, false, 39, 8), 47);

// 3. 所有登录阶段：根容器承接 topSafe，按钮不重复叠加，总偏移恒定
const loginStages = [
  AuthStage.WaitPhone,
  AuthStage.WaitQrCode,
  AuthStage.WaitCode,
  AuthStage.WaitPassword,
  AuthStage.WaitRegistration,
  AuthStage.LoggedOut
];
for (const stage of loginStages) {
  assert.equal(isStartupStage(stage, false), false, `${stage} should not be startup stage`);
  const rootTop = indexRootTopPadding(stage, false, 39);
  const btnTop = backToAccountTopPadding(stage, false, 39);
  assert.equal(rootTop, 39, `${stage} rootTop`);
  assert.equal(btnTop, 6, `${stage} btnTop`);
  assert.equal(rootTop + btnTop, 45, `${stage} total top offset`);
}

// 4. Ready 态与负数 topSafe 防御
assert.equal(indexRootTopPadding(AuthStage.Ready, false, 39), 0);
assert.equal(indexRootTopPadding(AuthStage.Init, true, 39), 39);
assert.equal(backToAccountTopPadding(AuthStage.Init, true, 39), 6);
assert.equal(indexRootTopPadding(AuthStage.WaitPhone, false, -10), 0);
assert.equal(backToAccountTopPadding(AuthStage.Init, false, -10), 6);

// 5. Index.ets 必须统一调用两个纯函数，避免布局条件漂移
assert.match(indexSrc, /indexRootTopPadding\(this\.stage,\s*this\.tdAccountSwitching,\s*this\.topSafe\)/);
assert.match(indexSrc, /backToAccountTopPadding\(this\.stage,\s*this\.tdAccountSwitching,\s*this\.topSafe\)/);

console.log('PASS: startupStage top-safe padding invariants and Index.ets wiring.');
