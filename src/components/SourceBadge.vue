<script setup lang="ts">
// 统一来源标识：
// - corner: 封面右下角 17px 单色图标角标（零占用歌名行宽，用于播放器浮岛）
// - icon:   14px 独立图标列（用于桌面歌曲列表）
// - pill:   轻量紧凑芯片（仅用于宽裕的非挤压场景）
import type { Source } from '../lib/types';
import Icon from './Icon.vue';

const props = withDefaults(
  defineProps<{
    source: Source;
    variant?: 'pill' | 'corner' | 'icon';
  }>(),
  { variant: 'pill' },
);

const label = () => (props.source === 'local' ? '本地音乐' : '网易云音乐');
</script>

<template>
  <span
    class="sm-src"
    :class="[`sm-src-${variant}`, `sm-src-${source}`]"
    :title="label()"
    :aria-label="label()"
    role="img"
  >
    <Icon
      v-if="variant === 'corner'"
      :name="source === 'local' ? 'folder' : 'cloud'"
      :size="10"
    />
    <Icon
      v-else-if="variant === 'icon'"
      :name="source === 'local' ? 'folder' : 'cloud'"
      :size="14"
    />
    <template v-else>{{ source === 'local' ? '本地' : '网易云' }}</template>
  </span>
</template>

<style scoped>
.sm-src {
  display: inline-flex;
  align-items: center;
  justify-content: center;
  flex-shrink: 0;
  line-height: 1;
}

.sm-src-corner {
  position: absolute;
  right: -2px;
  bottom: -2px;
  width: 17px;
  height: 17px;
  border-radius: 50%;
  background: var(--source-corner-bg);
  color: var(--source-corner-fg);
  border: 1px solid var(--source-corner-ring);
  box-shadow: 0 1px 4px rgba(0, 0, 0, 0.5);
  pointer-events: none;
}

.sm-src-icon {
  width: 24px;
  height: 24px;
  color: var(--muted);
  opacity: 0.85;
}
.sm-src-icon.sm-src-local {
  color: #5ca88a;
}

.sm-src-pill {
  height: var(--badge-h);
  padding: 0 var(--badge-px);
  border-radius: var(--badge-radius);
  font-size: var(--badge-font);
  font-weight: var(--badge-weight);
  white-space: nowrap;
}
.sm-src-pill.sm-src-local {
  background: rgba(31, 122, 58, 0.14);
  color: #1f7a3a;
}
.sm-src-pill.sm-src-netease {
  background: var(--accent-soft);
  color: var(--accent);
}
:global([data-theme='dark']) .sm-src-pill.sm-src-local {
  background: rgba(74, 222, 128, 0.16);
  color: #86efac;
}
</style>
