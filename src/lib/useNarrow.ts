import { onMounted, onUnmounted, ref, type Ref } from 'vue';

const QUERY = '(max-width: 700px)';
const narrowState = ref(typeof window !== 'undefined' && !!window.matchMedia?.(QUERY).matches);

let mql: MediaQueryList | null = null;
let listeners = 0;

function sync() {
  narrowState.value = !!mql?.matches;
}

/** 共享响应式窄屏状态（<=700px），避免多组件重复建 matchMedia 监听或在滚动热路径轮询。 */
export function useNarrow(onExitNarrow?: () => void): Ref<boolean> {
  let localHandler: (() => void) | null = null;
  onMounted(() => {
    if (typeof window === 'undefined' || !window.matchMedia) return;
    if (!mql) {
      mql = window.matchMedia(QUERY);
      sync();
    }
    if (listeners === 0) mql.addEventListener('change', sync);
    listeners++;
    if (onExitNarrow) {
      localHandler = () => {
        if (!mql?.matches) onExitNarrow();
      };
      mql.addEventListener('change', localHandler);
    }
  });
  onUnmounted(() => {
    if (!mql) return;
    if (localHandler) mql.removeEventListener('change', localHandler);
    listeners = Math.max(0, listeners - 1);
    if (listeners === 0) mql.removeEventListener('change', sync);
  });
  return narrowState;
}

export function isNarrowViewport(): boolean {
  return narrowState.value;
}
