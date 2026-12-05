// 智能体的图标（Lucide 名字 → 24×24 路径）与颜色（主题色名字 → 色值）。
// 图标来自 Lucide（https://lucide.dev ，ISC 许可），圆、矩形已换成 path。
import { Lucide } from './Lucide';

export class AgentIcon {
  name: string;
  d: string;

  constructor(name: string, d: string) {
    this.name = name;
    this.d = d;
  }
}

export const AGENT_ICONS: AgentIcon[] = [
  new AgentIcon('bot', 'M12 8V4H8M6 8h12a2 2 0 0 1 2 2v8a2 2 0 0 1 -2 2h-12a2 2 0 0 1 -2 -2v-8a2 2 0 0 1 2 -2zM2 14h2M20 14h2M15 13v2M9 13v2'),
  new AgentIcon('sparkles', Lucide.sparkles),
  new AgentIcon('code', 'M16 18l6-6-6-6M8 6l-6 6 6 6'),
  new AgentIcon('terminal', Lucide.terminal),
  new AgentIcon('languages', 'M5 8l6 6M4 14l6-6 2-3M2 5h12M7 2h1M22 22l-5-10-5 10M14 18h6'),
  new AgentIcon('book-open', 'M12 7v14M3 18a1 1 0 0 1-1-1V4a1 1 0 0 1 1-1h5a4 4 0 0 1 4 4 4 4 0 0 1 4-4h5a1 1 0 0 1 1 1v13a1 1 0 0 1-1 1h-6a3 3 0 0 0-3 3 3 3 0 0 0-3-3z'),
  new AgentIcon('pen-line', 'M12 20h9M16.376 3.622a1 1 0 0 1 3.002 3.002L7.368 18.635a2 2 0 0 1-.855.506l-2.872.838a.5.5 0 0 1-.62-.62l.838-2.872a2 2 0 0 1 .506-.854z'),
  new AgentIcon('file-text', 'M15 2H6a2 2 0 0 0-2 2v16a2 2 0 0 0 2 2h12a2 2 0 0 0 2-2V7ZM14 2v4a2 2 0 0 0 2 2h4M10 9H8M16 13H8M16 17H8'),
  new AgentIcon('search', Lucide.search),
  new AgentIcon('globe', 'M2 12a10 10 0 1 0 20 0a10 10 0 1 0 -20 0zM12 2a14.5 14.5 0 0 0 0 20 14.5 14.5 0 0 0 0-20M2 12h20'),
  new AgentIcon('brain', 'M12 5a3 3 0 1 0-5.997.125 4 4 0 0 0-2.526 5.77 4 4 0 0 0 .556 6.588A4 4 0 1 0 12 18ZM12 5a3 3 0 1 1 5.997.125 4 4 0 0 1 2.526 5.77 4 4 0 0 1-.556 6.588A4 4 0 1 1 12 18ZM12 5v13'),
  new AgentIcon('lightbulb', 'M15 14c.2-1 .7-1.7 1.5-2.5 1-.9 1.5-2.2 1.5-3.5A6 6 0 0 0 6 8c0 1 .2 2.2 1.5 3.5.7.7 1.3 1.5 1.5 2.5M9 18h6M10 22h4'),
  new AgentIcon('calculator', 'M6 2h12a2 2 0 0 1 2 2v16a2 2 0 0 1 -2 2h-12a2 2 0 0 1 -2 -2v-16a2 2 0 0 1 2 -2zM8 6h8M16 14v4M16 10h.01M12 10h.01M8 10h.01M12 14h.01M8 14h.01M12 18h.01M8 18h.01'),
  new AgentIcon('chart-line', 'M3 3v16a2 2 0 0 0 2 2h16M7 16l4-4 4 4 6-6'),
  new AgentIcon('database', 'M3 5a9 3 0 1 0 18 0a9 3 0 1 0 -18 0zM3 5v14a9 3 0 0 0 18 0V5M3 12a9 3 0 0 0 18 0'),
  new AgentIcon('server', Lucide.server),
  new AgentIcon('monitor', Lucide.monitor),
  new AgentIcon('cpu', Lucide.cpu),
  new AgentIcon('shield', Lucide.shield),
  new AgentIcon('wrench', 'M14.7 6.3a1 1 0 0 0 0 1.4l1.6 1.6a1 1 0 0 0 1.4 0l3.77-3.77a6 6 0 0 1-7.94 7.94l-6.91 6.91a2.12 2.12 0 0 1-3-3l6.91-6.91a6 6 0 0 1 7.94-7.94l-3.76 3.76z'),
  new AgentIcon('palette', 'M12 22a1 1 0 0 1 0-20 10 9 0 0 1 10 9 5 5 0 0 1-5 5h-2.25a1.75 1.75 0 0 0-1.4 2.8l.3.4a1.75 1.75 0 0 1-1.4 2.8zM13 6.5a.5.5 0 1 0 1 0a.5.5 0 1 0 -1 0zM17 10.5a.5.5 0 1 0 1 0a.5.5 0 1 0 -1 0zM6 12.5a.5.5 0 1 0 1 0a.5.5 0 1 0 -1 0zM8 7.5a.5.5 0 1 0 1 0a.5.5 0 1 0 -1 0z'),
  new AgentIcon('image', Lucide.image),
  new AgentIcon('camera', Lucide.camera),
  new AgentIcon('music', 'M9 18V5l12-2v13M3 18a3 3 0 1 0 6 0a3 3 0 1 0 -6 0zM15 16a3 3 0 1 0 6 0a3 3 0 1 0 -6 0z'),
  new AgentIcon('mail', Lucide.mail),
  new AgentIcon('calendar', 'M5 4h14a2 2 0 0 1 2 2v14a2 2 0 0 1 -2 2h-14a2 2 0 0 1 -2 -2v-14a2 2 0 0 1 2 -2zM8 2v4M16 2v4M3 10h18'),
  new AgentIcon('clock', Lucide.clock),
  new AgentIcon('briefcase', 'M16 20V4a2 2 0 0 0-2-2h-4a2 2 0 0 0-2 2v16M4 6h16a2 2 0 0 1 2 2v10a2 2 0 0 1 -2 2h-16a2 2 0 0 1 -2 -2v-10a2 2 0 0 1 2 -2z'),
  new AgentIcon('graduation-cap', 'M21.42 10.922a1 1 0 0 0-.019-1.838L12.83 5.18a2 2 0 0 0-1.66 0L2.6 9.08a1 1 0 0 0 0 1.832l8.57 3.908a2 2 0 0 0 1.66 0zM22 10v6M6 12.5V16a6 3 0 0 0 12 0v-3.5'),
  new AgentIcon('heart', 'M19 14c1.49-1.46 3-3.21 3-5.5A5.5 5.5 0 0 0 16.5 3c-1.76 0-3 .5-4.5 2-1.5-1.5-2.74-2-4.5-2A5.5 5.5 0 0 0 2 8.5c0 2.3 1.5 4.05 3 5.5l7 7Z'),
  new AgentIcon('star', 'M11.525 2.295a.53.53 0 0 1 .95 0l2.31 4.679a2.123 2.123 0 0 0 1.595 1.16l5.166.756a.53.53 0 0 1 .294.904l-3.736 3.638a2.123 2.123 0 0 0-.611 1.878l.882 5.14a.53.53 0 0 1-.771.56l-4.618-2.428a2.122 2.122 0 0 0-1.973 0L6.396 21.01a.53.53 0 0 1-.77-.56l.881-5.139a2.122 2.122 0 0 0-.611-1.879L2.16 9.795a.53.53 0 0 1 .294-.906l5.165-.755a2.122 2.122 0 0 0 1.597-1.16z'),
  new AgentIcon('rocket', 'M4.5 16.5c-1.5 1.26-2 5-2 5s3.74-.5 5-2c.71-.84.7-2.13-.09-2.91a2.18 2.18 0 0 0-2.91-.09zM12 15l-3-3a22 22 0 0 1 2-3.95A12.88 12.88 0 0 1 22 2c0 2.72-.78 7.5-6 11a22.35 22.35 0 0 1-4 2zM9 12H4s.55-3.03 2-4c1.62-1.08 5 0 5 0M12 15v5s3.03-.55 4-2c1.08-1.62 0-5 0-5'),
  new AgentIcon('map', 'M14.106 5.553a2 2 0 0 0 1.788 0l3.659-1.83A1 1 0 0 1 21 4.619v12.764a1 1 0 0 1-.553.894l-4.553 2.277a2 2 0 0 1-1.788 0l-4.212-2.106a2 2 0 0 0-1.788 0l-3.659 1.83A1 1 0 0 1 3 19.381V6.618a1 1 0 0 1 .553-.894l4.553-2.277a2 2 0 0 1 1.788 0zM15 5.764v15M9 3.236v15'),
  new AgentIcon('shopping-cart', 'M7 21a1 1 0 1 0 2 0a1 1 0 1 0 -2 0zM18 21a1 1 0 1 0 2 0a1 1 0 1 0 -2 0zM2.05 2.05h2l2.66 12.42a2 2 0 0 0 2 1.58h9.78a2 2 0 0 0 1.95-1.57l1.65-7.43H5.12'),
  new AgentIcon('messages-square', 'M14 9a2 2 0 0 1-2 2H6l-4 4V4a2 2 0 0 1 2-2h8a2 2 0 0 1 2 2zM18 9h2a2 2 0 0 1 2 2v11l-4-4h-6a2 2 0 0 1-2-2v-1'),
  new AgentIcon('list-checks', 'M3 17l2 2 4-4M3 7l2 2 4-4M13 6h8M13 12h8M13 18h8'),
  new AgentIcon('folder', Lucide.folder),
  new AgentIcon('user', Lucide.userRound),
  new AgentIcon('flask-conical', 'M14 2v6a2 2 0 0 0 .245.96l5.51 10.08A2 2 0 0 1 18 22H6a2 2 0 0 1-1.755-2.96l5.51-10.08A2 2 0 0 0 10 8V2M6.453 15h11.094M8.5 2h7'),
  new AgentIcon('scale', Lucide.scale),
];

export function agentIconPath(name: string): string {
  const i = AGENT_ICONS.find((x: AgentIcon) => x.name === name);
  return i !== undefined ? i.d : AGENT_ICONS[0].d;
}

export class AgentColor {
  name: string;
  label: string;
  hex: string;

  constructor(name: string, label: string, hex: string) {
    this.name = name;
    this.label = label;
    this.hex = hex;
  }
}

/** 智能体颜色（存名字；也接受 #RRGGBB）。 */
export const AGENT_COLORS: AgentColor[] = [
  new AgentColor('lemon', '柠檬黄', '#E0C200'),
  new AgentColor('green', '绿', '#3DB83A'),
  new AgentColor('teal', '青', '#14A3A3'),
  new AgentColor('blue', '蓝', '#2A62D6'),
  new AgentColor('indigo', '靛', '#5B5BD6'),
  new AgentColor('purple', '紫', '#9B51E0'),
  new AgentColor('pink', '粉', '#E5488A'),
  new AgentColor('red', '红', '#E5484D'),
  new AgentColor('orange', '橙', '#F08C00'),
  new AgentColor('gray', '灰', '#6B7280'),
];

export function agentColorHex(name: string): string {
  if (name.startsWith('#') && name.length === 7) {
    return name;
  }
  const c = AGENT_COLORS.find((x: AgentColor) => x.name === name);
  return c !== undefined ? c.hex : AGENT_COLORS[0].hex;
}
