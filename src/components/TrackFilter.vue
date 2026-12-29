<script setup lang="ts">
// 歌单内筛选：紧凑搜索框，非空时显示清除按钮。
import Icon from './Icon.vue';

const model = defineModel<string>({ default: '' });
withDefaults(defineProps<{ placeholder?: string }>(), {
  placeholder: '筛选当前歌单（支持拼音 / 首字母）',
});

function clear() {
  model.value = '';
}
</script>

<template>
  <div class="tf" :class="{ filled: !!model }">
    <span class="ico" aria-hidden="true"><Icon name="search" :size="14" /></span>
    <input
      v-model="model"
      type="search"
      class="inp"
      :placeholder="placeholder"
      autocomplete="off"
      spellcheck="false"
      enterkeyhint="search"
    />
    <button
      v-if="model"
      type="button"
      class="clr"
      title="清除"
      aria-label="清除筛选"
      @click="clear"
    >
      <Icon name="x" :size="12" />
    </button>
  </div>
</template>

<style scoped>
.tf {
  display: flex;
  align-items: center;
  gap: 8px;
  height: var(--btn-h);
  padding: 0 8px 0 14px;
  border-radius: var(--radius-pill);
  background: var(--fill-secondary);
  border: 0.5px solid var(--border);
  box-sizing: border-box;
  transition:
    background var(--dur-fast) var(--ease-swift),
    border-color var(--dur-fast) var(--ease-swift);
  min-width: 0;
  width: 100%;
  /* 父级 .body 是纵向 flex：绝不能 flex:1，否则会纵向撑满半个面板 */
  flex: 0 0 var(--btn-h);
  align-self: stretch;
  min-height: var(--btn-h);
  max-height: var(--btn-h);
  overflow: hidden;
  margin-bottom: var(--space-2);
}
.tf:focus-within {
  background: var(--fill-secondary-hover);
  border-color: var(--border-strong);
}
.ico {
  flex-shrink: 0;
  color: var(--muted);
  display: inline-flex;
  line-height: 0;
}
.inp {
  flex: 1;
  min-width: 0;
  border: 0 !important;
  background: transparent !important;
  box-shadow: none !important;
  padding: 0 !important;
  height: auto !important;
  min-height: 0 !important;
  font-size: 13.5px;
  font-weight: 500;
  color: var(--text);
  outline: none;
}
.inp::placeholder {
  color: var(--muted);
  font-weight: 400;
}
.inp::-webkit-search-cancel-button,
.inp::-webkit-search-decoration {
  -webkit-appearance: none;
  appearance: none;
}
.clr {
  flex-shrink: 0;
  width: 24px;
  height: 24px;
  min-width: 24px;
  min-height: 24px;
  padding: 0;
  border: 0;
  box-shadow: none;
  border-radius: 50%;
  background: var(--hover);
  color: var(--muted);
  display: inline-flex;
  align-items: center;
  justify-content: center;
  cursor: pointer;
  line-height: 0;
}
@media (hover: hover) and (pointer: fine) {
  .clr:hover {
    background: var(--selected);
    color: var(--text);
  }
}
@media (max-width: 700px) {
  .inp {
    font-size: 16px;
  }
  .clr {
    width: 36px;
    height: 36px;
    min-width: 36px;
    min-height: 36px;
  }
}
</style>
