<script setup lang="ts">
import { onMounted, ref } from 'vue'
import { Globe } from 'lucide-vue-next'
import * as api from '../api'
import { timeLabel } from '../util'
import { confirm, toast } from '@/utils/feedback'

// 已保存的网站密码：worker 内置浏览器「填写登录信息」时保存的账号（docs/worker-browser.md 3.5）
const list = ref<api.SavedCredential[]>([])
const loaded = ref(false)
async function load() {
  try {
    list.value = await api.credentials()
  } catch {
    /* 已统一提示 */
  } finally {
    loaded.value = true
  }
}
onMounted(load)

async function remove(c: api.SavedCredential) {
  if (!(await confirm({ title: `删除「${c.origin}」的密码？`, content: `账号 ${c.username || '—'}，删除后不能恢复。`, okText: '删除', danger: true }))) return
  try {
    await api.deleteCredential(c.id)
    toast.success('已删除')
    list.value = list.value.filter((x) => x.id !== c.id)
  } catch {
    /* 已统一提示 */
  }
}
</script>

<template>
  <div>
    <h2 class="ch-h2">网站密码</h2>
    <div class="ch-card-title">已保存的网站密码</div>
    <div class="ch-card">
      <div v-for="c in list" :key="c.id" class="ch-row">
        <Globe :size="18" class="dic" />
        <div class="lbl">
          {{ c.origin }}
          <div class="sub">{{ c.username || '—' }} · {{ c.last_used_at ? '上次使用 ' + timeLabel(c.last_used_at) : '未使用' }}</div>
        </div>
        <a-button size="small" @click="remove(c)">删除</a-button>
      </div>
      <div v-if="!loaded" class="ch-row"><span class="secondary">正在加载…</span></div>
      <div v-else-if="!list.length" class="ch-row"><span class="secondary">没有保存的密码</span></div>
    </div>
  </div>
</template>

<style scoped>
.dic {
  color: var(--lm-text-2);
  flex: none;
}
.lbl {
  min-width: 0;
  overflow-wrap: anywhere;
}
</style>
