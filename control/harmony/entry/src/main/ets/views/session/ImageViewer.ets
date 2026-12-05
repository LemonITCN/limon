import { image } from '@kit.ImageKit';
import { app } from '../../model/AppModel';
import { saveBytes } from '../../core/Files';
import { Lucide } from '../../theme/Lucide';
import { IconButton } from '../../components/Icon';

export class ViewerImage {
  name: string;
  data: Uint8Array;
  pixelMap: image.PixelMap;

  constructor(name: string, data: Uint8Array, pixelMap: image.PixelMap) {
    this.name = name;
    this.data = data;
    this.pixelMap = pixelMap;
  }
}

@ObservedV2
export class ViewerState {
  @Trace current: ViewerImage | null = null;

  async show(name: string, data: Uint8Array): Promise<void> {
    try {
      const ab = data.buffer.slice(data.byteOffset, data.byteOffset + data.byteLength);
      const src = image.createImageSource(ab);
      const pm = await src.createPixelMap();
      src.release();
      this.current = new ViewerImage(name, data, pm);
    } catch (e) {
      app.showToast('图片打不开', true);
    }
  }
}

export const viewer: ViewerState = new ViewerState();

/** 原生全屏看图：双指缩放、拖动、双击复位，可保存。 */
@ComponentV2
export struct ImageViewer {
  @Local scaleV: number = 1;
  @Local baseScale: number = 1;
  @Local offX: number = 0;
  @Local offY: number = 0;
  @Local baseX: number = 0;
  @Local baseY: number = 0;

  private reset(): void {
    this.scaleV = 1;
    this.baseScale = 1;
    this.offX = 0;
    this.offY = 0;
    this.baseX = 0;
    this.baseY = 0;
  }

  private async save(): Promise<void> {
    const cur = viewer.current;
    const ctx = app.context;
    if (cur === null || ctx === null) {
      return;
    }
    try {
      if (await saveBytes(ctx, cur.name.length > 0 ? cur.name : 'image.png', cur.data)) {
        app.showToast('已保存');
      }
    } catch (e) {
      app.showToast('保存失败', true);
    }
  }

  build() {
    Stack({ alignContent: Alignment.TopEnd }) {
      if (viewer.current !== null) {
        Image(viewer.current.pixelMap)
          .objectFit(ImageFit.Contain)
          .width('100%')
          .height('100%')
          .scale({ x: this.scaleV, y: this.scaleV })
          .translate({ x: this.offX, y: this.offY })
          .gesture(
            GestureGroup(GestureMode.Parallel,
              PinchGesture()
                .onActionUpdate((e: GestureEvent) => {
                  this.scaleV = Math.min(6, Math.max(1, this.baseScale * e.scale));
                })
                .onActionEnd(() => {
                  this.baseScale = this.scaleV;
                }),
              PanGesture()
                .onActionUpdate((e: GestureEvent) => {
                  if (this.scaleV > 1) {
                    this.offX = this.baseX + e.offsetX;
                    this.offY = this.baseY + e.offsetY;
                  }
                })
                .onActionEnd(() => {
                  this.baseX = this.offX;
                  this.baseY = this.offY;
                }),
              TapGesture({ count: 2 }).onAction(() => this.reset())
            )
          )
      }
      Row({ space: 8 }) {
        IconButton({ d: Lucide.download, color: Color.White, bg: '#33FFFFFF', onTap: () => { this.save(); } })
        IconButton({ d: Lucide.x, color: Color.White, bg: '#33FFFFFF', onTap: () => { viewer.current = null; } })
      }
      .padding(12)
    }
    .width('100%')
    .height('100%')
    .backgroundColor(Color.Black)
  }
}
