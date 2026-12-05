<script setup lang="ts">
import logo from '@/assets/mascot.svg'

withDefaults(defineProps<{ size?: number }>(), { size: 28 })
</script>

<template>
  <img :src="logo" :width="size" :height="size" alt="Limon" class="brand-logo" />
</template>

<style scoped>
.brand-logo {
  display: block;
  border-radius: 22%;
  flex: none;
}
</style>
