// 智能体的图标与颜色：与各端同一张表（docs/platform.md 1.1），存名字；不认识的名字用 bot / lemon。
import type { Component } from 'vue'
import { BookOpen, Bot, Brain, Briefcase, Calculator, Calendar, Camera, ChartLine, Clock, Code, Cpu, Database, FileText, FlaskConical, Folder, Globe, GraduationCap, Heart, Image, Languages, Lightbulb, ListChecks, Mail, Map, MessagesSquare, Monitor, Music, Palette, PenLine, Rocket, Scale, Search, Server, Shield, ShoppingCart, Sparkles, Star, Terminal, User, Wrench } from 'lucide-vue-next'

export const AGENT_ICONS: Record<string, Component> = {
  'bot': Bot,
  'sparkles': Sparkles,
  'code': Code,
  'terminal': Terminal,
  'languages': Languages,
  'book-open': BookOpen,
  'pen-line': PenLine,
  'file-text': FileText,
  'search': Search,
  'globe': Globe,
  'brain': Brain,
  'lightbulb': Lightbulb,
  'calculator': Calculator,
  'chart-line': ChartLine,
  'database': Database,
  'server': Server,
  'monitor': Monitor,
  'cpu': Cpu,
  'shield': Shield,
  'wrench': Wrench,
  'palette': Palette,
  'image': Image,
  'camera': Camera,
  'music': Music,
  'mail': Mail,
  'calendar': Calendar,
  'clock': Clock,
  'briefcase': Briefcase,
  'graduation-cap': GraduationCap,
  'heart': Heart,
  'star': Star,
  'rocket': Rocket,
  'map': Map,
  'shopping-cart': ShoppingCart,
  'messages-square': MessagesSquare,
  'list-checks': ListChecks,
  'folder': Folder,
  'user': User,
  'flask-conical': FlaskConical,
  'scale': Scale,
}

export const AGENT_ICON_NAMES = Object.keys(AGENT_ICONS)

export const AGENT_COLORS: { value: string; label: string; hex: string }[] = [
  { value: 'lemon', label: '柠檬黄', hex: '#E0C200' },
  { value: 'green', label: '绿', hex: '#3DB83A' },
  { value: 'teal', label: '青', hex: '#14A3A3' },
  { value: 'blue', label: '蓝', hex: '#2A62D6' },
  { value: 'indigo', label: '靛', hex: '#5B5BD6' },
  { value: 'purple', label: '紫', hex: '#9B51E0' },
  { value: 'pink', label: '粉', hex: '#E5488A' },
  { value: 'red', label: '红', hex: '#E5484D' },
  { value: 'orange', label: '橙', hex: '#F08C00' },
  { value: 'gray', label: '灰', hex: '#6B7280' },
]

export function iconOf(name: string): Component {
  return AGENT_ICONS[name] ?? Bot
}

export function colorHex(name: string): string {
  return (AGENT_COLORS.find((c) => c.value === name) ?? AGENT_COLORS[0]).hex
}
