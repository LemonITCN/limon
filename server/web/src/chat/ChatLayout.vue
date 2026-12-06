<script setup lang="ts">
import { computed, onBeforeUnmount, onMounted, watch } from 'vue'
import { useRoute, useRouter } from 'vue-router'
import { notify } from '@/utils/feedback'
import SideBar from './components/SideBar.vue'
import ChatPane from './components/ChatPane.vue'
import RenameModal from './components/RenameModal.vue'
import ImageViewer from './components/ImageViewer.vue'
import UnlockOverlay from './components/UnlockOverlay.vue'
import * as api from './api'
import { chat, chatPrefs, connect, disconnect, loadBasics, onNotification } from './store'
import { ui } from './ui'

// 网页聊天外壳（docs/ui.md 2）：宽屏左侧会话栏 + 右侧主区；窄屏侧栏收进抽屉
const route = useRoute()
const router = useRouter()
const isChat = computed(() => route.name === 'chat-new' || route.name === 'chat-session')

onMounted(async () => {
  // 两步验证为「每次进入」时，打开网页就要解锁（与客户端冷启动一致）
  if (chat.me?.security.twofa_mode === 'launch' && !chat.locked && !sessionStorage.getItem('limon-web-unlocked')) {
    try {
      await api.lock()
      chat.locked = true
    } catch {
      /* 忽略 */
    }
  }
  if (!chat.locked) {
    connect()
    loadBasics()
  }
})
onBeforeUnmount(() => disconnect())

// 同一个标签页里解锁过就不再每次刷新都锁（关掉标签页后重新打开才要求）
watch(
  () => chat.locked,
  (l) => {
    try {
      if (l) sessionStorage.removeItem('limon-web-unlocked')
      else sessionStorage.setItem('limon-web-unlocked', '1')
    } catch {
      /* 忽略 */
    }
  },
)

const KIND_TITLE: Record<string, string> = { task_done: '定时任务完成', task_failed: '定时任务失败', confirm: '需要确认', session_error: '会话出错' }

const off = onNotification((n: api.Notification) => {
  const here = n.session_id && route.name === 'chat-session' && route.params.id === n.session_id && document.visibilityState === 'visible'
  if (here) return
  const open = () => {
    if (n.session_id) router.push('/c/' + n.session_id)
    else router.push('/notifications')
  }
  if (chatPrefs.systemNotify && document.visibilityState !== 'visible' && 'Notification' in window && Notification.permission === 'granted') {
    const sys = new Notification(n.title || KIND_TITLE[n.kind] || 'Limon', { body: n.body, tag: n.id, icon: '/limon.svg' })
    sys.onclick = () => {
      window.focus()
      open()
      sys.close()
    }
    return
  }
  notify({ title: n.title || KIND_TITLE[n.kind] || '通知', body: n.body, onClick: open })
})
onBeforeUnmount(off)
</script>

<template>
  <div class="shell" :class="{ narrow: ui.narrow }">
    <aside v-if="!ui.narrow && !ui.sideCollapsed" class="side">
      <SideBar />
    </aside>
    <a-drawer v-if="ui.narrow" v-model:open="ui.drawer" placement="left" :size="300" :closable="false" :styles="{ body: { padding: 0 } }" class="side-drawer">
      <SideBar />
    </a-drawer>

    <main class="main">
      <ChatPane v-show="isChat" />
      <div v-if="!isChat" class="page-host">
        <router-view />
      </div>
    </main>

    <RenameModal />
    <ImageViewer />
    <UnlockOverlay v-if="chat.locked" />
  </div>
</template>

<style scoped>
.shell {
  display: flex;
  height: 100vh;
  height: 100dvh;
  overflow: hidden;
  background: var(--ch-main);
}
.side {
  width: 272px;
  flex: none;
  border-right: 1px solid var(--lm-border);
  min-height: 0;
}
.main {
  flex: 1;
  min-width: 0;
  min-height: 0;
  display: flex;
  flex-direction: column;
}
.main > * {
  flex: 1;
  min-height: 0;
}
.page-host {
  display: flex;
  flex-direction: column;
  min-height: 0;
}
</style>
