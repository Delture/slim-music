<script setup lang="ts">
import { dismissUpdate, installUpdate, updater } from '../lib/updater';
</script>

<template>
  <Transition name="sm-toast">
    <div v-if="updater.prompt" class="update-prompt lg-glass lg-glass--strong">
      <div class="up-title">新版本 v{{ updater.latest }}</div>
      <template v-if="updater.downloading">
        <div class="up-bar">
          <i :style="{ width: (updater.progress < 0 ? 100 : updater.progress * 100) + '%' }" />
        </div>
        <div class="muted">{{ updater.progress < 0 ? '下载中…' : Math.round(updater.progress * 100) + '%' }}</div>
      </template>
      <div v-else class="up-actions">
        <button type="button" @click="dismissUpdate">稍后</button>
        <button type="button" class="primary" @click="installUpdate">更新</button>
      </div>
      <div v-if="updater.error" class="up-err">{{ updater.error }}</div>
    </div>
  </Transition>
</template>

<style scoped>
.update-prompt {
  position: fixed;
  right: 16px;
  bottom: 80px;
  z-index: 1000;
  width: 248px;
  padding: 14px 16px;
  border-radius: 16px;
  color: var(--text);
  font-size: 13px;
}
.up-title {
  font-weight: 600;
  margin-bottom: 10px;
}
.up-actions {
  display: flex;
  justify-content: flex-end;
  gap: 8px;
}
.up-bar {
  height: 4px;
  border-radius: 999px;
  background: rgba(128, 128, 136, 0.28);
  overflow: hidden;
  margin-bottom: 6px;
}
.up-bar i {
  display: block;
  height: 100%;
  background: var(--accent);
}
.up-err {
  margin-top: 6px;
  color: var(--btn-danger-fg);
  word-break: break-all;
}
@media (max-width: 700px) {
  .update-prompt {
    left: 12px;
    right: 12px;
    width: auto;
    bottom: calc(134px + env(safe-area-inset-bottom, 0px));
  }
}
</style>
