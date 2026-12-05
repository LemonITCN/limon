<script setup lang="ts">
import { computed } from 'vue'
import { theme } from 'antdv-next'
import zhCN from 'antdv-next/locale/zh_CN'
import { isDark } from '@/stores/prefs'
import AppBridge from '@/components/AppBridge.vue'

// 主色柠檬黄：深色主题直接用 #FFE73C；浅色主题强调色用 #C9A800（黄在白底上看不清），按钮上的字一律深色。
const themeConfig = computed(() => {
  const dark = isDark.value
  const accentText = dark ? '#FFE73C' : '#8A7300'
  const onBrand = '#1F2328'
  return {
    algorithm: dark ? theme.darkAlgorithm : theme.defaultAlgorithm,
    token: {
      colorPrimary: dark ? '#FFE73C' : '#C9A800',
      colorInfo: dark ? '#6F9CFF' : '#2A62D6',
      colorSuccess: dark ? '#5AD94C' : '#2F9E44',
      colorWarning: '#F5A524',
      colorError: '#E5484D',
      colorLink: accentText,
      colorLinkHover: dark ? '#FFF08A' : '#6B5900',
      colorPrimaryText: accentText,
      colorPrimaryTextHover: dark ? '#FFF08A' : '#6B5900',
      borderRadius: 10,
      borderRadiusLG: 12,
      fontSize: 14,
      controlHeight: 34,
      fontFamily:
        '-apple-system, BlinkMacSystemFont, "Segoe UI", "PingFang SC", "Hiragino Sans GB", "Microsoft YaHei", "Helvetica Neue", Arial, sans-serif',
      ...(dark
        ? { colorBgLayout: '#141618', colorBgContainer: '#1C1F22', colorBgElevated: '#22262A', colorBorder: '#33383E', colorBorderSecondary: '#2A2E33', colorText: '#EDEEF0' }
        : { colorBgLayout: '#F5F6F7', colorBorder: '#DCDFE3', colorBorderSecondary: '#E6E8EB', colorText: '#1F2328' }),
    },
    components: {
      Button: { primaryColor: onBrand, primaryShadow: 'none', defaultShadow: 'none', dangerShadow: 'none', fontWeight: 500 },
      Radio: { buttonSolidCheckedColor: onBrand },
      Switch: { handleBg: '#FFFFFF' },
      Tabs: { itemSelectedColor: accentText, itemHoverColor: accentText, itemActiveColor: accentText, inkBarColor: dark ? '#FFE73C' : '#C9A800' },
      Pagination: { itemActiveColor: accentText },
      Menu: {
        darkItemBg: 'transparent',
        darkSubMenuItemBg: 'transparent',
        darkPopupBg: '#17191C',
        darkItemColor: '#A5ABB2',
        darkItemHoverColor: '#F1F3F5',
        darkItemHoverBg: 'rgba(255,255,255,0.06)',
        darkItemSelectedBg: 'rgba(255,231,60,0.14)',
        darkItemSelectedColor: '#FFE73C',
        darkGroupTitleColor: '#5F656C',
        itemBorderRadius: 8,
        itemMarginInline: 10,
        itemHeight: 38,
        iconSize: 16,
        collapsedIconSize: 17,
      },
      Table: {
        headerBg: dark ? '#202327' : '#F8F9FA',
        headerColor: dark ? '#9BA1A8' : '#5D6470',
        headerSplitColor: 'transparent',
        rowHoverBg: dark ? '#22262A' : '#F7F8F9',
      },
      Tag: { defaultBg: dark ? '#262A2F' : '#F2F4F7' },
      Modal: { titleFontSize: 16 },
    },
  }
})
</script>

<template>
  <a-config-provider :locale="zhCN" :theme="themeConfig" :button="{ autoInsertSpace: false }">
    <a-app>
      <AppBridge>
        <router-view />
      </AppBridge>
    </a-app>
  </a-config-provider>
</template>
