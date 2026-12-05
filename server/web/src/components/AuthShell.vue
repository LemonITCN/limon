<script setup lang="ts">
import BrandLogo from '@/components/BrandLogo.vue'
import InfoTip from '@/components/InfoTip.vue'

defineProps<{ title: string; fingerprint?: string }>()
</script>

<template>
  <div class="auth">
    <div class="card">
      <div class="brand">
        <BrandLogo :size="56" />
        <div>
          <div class="name">Limon</div>
          <div class="sub">服务器管理后台</div>
        </div>
      </div>
      <h2 class="title">{{ title }}</h2>
      <slot />
      <div v-if="fingerprint" class="fp">
        <div class="fp-head">
          证书指纹
          <InfoTip text="浏览器提示证书不受信任时，请核对这里的指纹与服务器终端（limon-server status）显示的一致，确认连的是自己的服务器。" />
        </div>
        <code class="fp-val">{{ fingerprint }}</code>
      </div>
    </div>
  </div>
</template>

<style scoped>
.auth {
  min-height: 100vh;
  display: flex;
  align-items: flex-start;
  justify-content: center;
  padding: 10vh 16px 40px;
}
.card {
  width: 100%;
  max-width: 420px;
  background: var(--lm-surface);
  border: 1px solid var(--lm-border);
  border-radius: 14px;
  padding: 28px 28px 24px;
}
.brand {
  display: flex;
  align-items: center;
  gap: 12px;
  margin-bottom: 22px;
}
.name {
  font-weight: 700;
  font-size: 17px;
  line-height: 1.2;
}
.sub {
  font-size: 12px;
  color: var(--lm-text-2);
}
.title {
  font-size: 18px;
  font-weight: 650;
  margin: 0 0 18px;
}
.fp {
  margin-top: 22px;
  padding-top: 14px;
  border-top: 1px solid var(--lm-border);
}
.fp-head {
  font-size: 12.5px;
  color: var(--lm-text-2);
  margin-bottom: 6px;
}
.fp-val {
  display: block;
  font-family: var(--lm-mono);
  font-size: 11.5px;
  color: var(--lm-text-2);
  word-break: break-all;
  line-height: 1.5;
}
</style>
