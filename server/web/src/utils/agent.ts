// 智能体的图标（Lucide 名字）与颜色（主题色，docs/ui.md 第 1 节）。
import type { Component } from 'vue'
import { BookOpen, Bot, Brain, Briefcase, Bug, Calculator, Calendar, Camera, ChartColumn, ClipboardList, Cloud, Code, Cpu, Database, FileText, Folder, Globe, GraduationCap, Heart, Image, Languages, Lightbulb, Mail, MapPin, MessageSquare, Music, Palette, PenTool, Plane, Rocket, Scale, Search, Server, Shield, ShoppingCart, Sparkles, Stethoscope, Terminal, Utensils, Wrench } from 'lucide-vue-next'

export const AGENT_ICONS: Record<string, Component> = {
  'bot': Bot,
  'sparkles': Sparkles,
  'languages': Languages,
  'code': Code,
  'terminal': Terminal,
  'file-text': FileText,
  'book-open': BookOpen,
  'pen-tool': PenTool,
  'palette': Palette,
  'image': Image,
  'calculator': Calculator,
  'chart-column': ChartColumn,
  'database': Database,
  'globe': Globe,
  'search': Search,
  'mail': Mail,
  'calendar': Calendar,
  'briefcase': Briefcase,
  'graduation-cap': GraduationCap,
  'lightbulb': Lightbulb,
  'wrench': Wrench,
  'shield': Shield,
  'bug': Bug,
  'rocket': Rocket,
  'music': Music,
  'camera': Camera,
  'map-pin': MapPin,
  'shopping-cart': ShoppingCart,
  'heart': Heart,
  'message-square': MessageSquare,
  'brain': Brain,
  'cpu': Cpu,
  'server': Server,
  'cloud': Cloud,
  'folder': Folder,
  'clipboard-list': ClipboardList,
  'scale': Scale,
  'stethoscope': Stethoscope,
  'plane': Plane,
  'utensils': Utensils,
}

export const AGENT_ICON_NAMES = Object.keys(AGENT_ICONS)

/** 颜色存十六进制，取自主题色 */
export const AGENT_COLORS: { value: string; label: string }[] = [
  { value: '#FFE73C', label: '柠檬黄' },
  { value: '#5AD94C', label: '绿' },
  { value: '#F5A524', label: '橙' },
  { value: '#E5484D', label: '红' },
  { value: '#6B7280', label: '灰' },
]

export function iconOf(name: string): Component {
  return AGENT_ICONS[name] ?? Bot
}
