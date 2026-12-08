package cn.lemonit.limon

import android.app.Application
import androidx.lifecycle.DefaultLifecycleObserver
import androidx.lifecycle.LifecycleOwner
import androidx.lifecycle.ProcessLifecycleOwner
import cn.lemonit.limon.app.AndroidPlatform
import cn.lemonit.limon.app.AppModel
import cn.lemonit.limon.backend.Core
import cn.lemonit.limon.browser.BrowserManager
import cn.lemonit.limon.data.KeystoreBox
import cn.lemonit.limon.data.Store
import cn.lemonit.limon.location.LocationService
import kotlinx.coroutines.MainScope

class LimonApplication : Application() {
    lateinit var platform: AndroidPlatform
        private set
    lateinit var model: AppModel
        private set
    /** 内置浏览器（整个 App 一份，收事件流里的 browser_call） */
    lateinit var browser: BrowserManager
        private set
    /** AI 获取位置（收事件流里的 location_call） */
    lateinit var location: LocationService
        private set

    override fun onCreate() {
        super.onCreate()
        val scope = MainScope()
        platform = AndroidPlatform(this)
        model = AppModel(Store(this, KeystoreBox(), scope), Core, platform, scope)
        model.updater.platform = platform
        browser = BrowserManager(this, model)
        location = LocationService(this, model)
        // 事件流随前后台断开 / 重连；回前台按 docs/security.md 2.3 处理解锁
        ProcessLifecycleOwner.get().lifecycle.addObserver(object : DefaultLifecycleObserver {
            override fun onStart(owner: LifecycleOwner) = model.onForeground()
            override fun onStop(owner: LifecycleOwner) = model.onBackground()
        })
        model.start()
    }
}
