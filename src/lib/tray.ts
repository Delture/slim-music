// 托盘：右侧图标 + 右键菜单控制播放。
import { listen } from '@tauri-apps/api/event';
import { next, prev, togglePlay } from './player';

export async function bindTrayBridge() {
  await listen<string>('player-cmd', (e) => {
    switch (e.payload) {
      case 'toggle':
        togglePlay();
        break;
      case 'prev':
        prev();
        break;
      case 'next':
        next();
        break;
    }
  });
}
