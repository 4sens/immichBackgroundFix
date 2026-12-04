package app.alextran.immich.background

import android.content.Context

class UploadHandoverApiImpl(context: Context) : UploadHandoverApi {
  private val ctx: Context = context.applicationContext

  override fun start(title: String, body: String): Boolean = UploadHandoverService.start(ctx, title, body)

  override fun update(title: String, body: String, progressPercent: Long?) =
    UploadHandoverService.update(title, body, progressPercent?.toInt())

  override fun stop() = UploadHandoverService.stop()
}
