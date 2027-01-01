// Copyright 2013 The Flutter Authors
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.
package io.flutter.plugins.videoplayer.platformview

import android.content.Context
import android.graphics.Color
import android.os.Build
import android.view.Gravity
import android.view.Surface
import android.view.SurfaceHolder
import android.view.SurfaceView
import android.view.View
import android.widget.FrameLayout
import androidx.annotation.OptIn
import androidx.media3.common.Player
import androidx.media3.common.VideoSize
import androidx.media3.common.util.UnstableApi
import androidx.media3.exoplayer.ExoPlayer
import io.flutter.plugin.platform.PlatformView
import io.flutter.plugins.videoplayer.VideoPlayer
import kotlin.math.roundToInt

/**
 * A class used to create a native video view that can be embedded in a Flutter app. It wraps an
 * [ExoPlayer] instance and displays its video content inside a full-viewport opaque black
 * container so ultrawide letterbox bars are rendered natively rather than exposing the
 * underlying FlutterSurfaceView swapchain.
 */
internal class PlatformVideoView
@OptIn(UnstableApi::class)
constructor(
    context: Context,
    exoPlayer: ExoPlayer,
    private val videoPlayer: VideoPlayer?
) : PlatformView {
  @OptIn(UnstableApi::class)
  constructor(context: Context, exoPlayer: ExoPlayer) : this(context, exoPlayer, null)

  private val surfaceView: SurfaceView = VideoSurfaceView(context, exoPlayer)
  private val container = LetterboxContainerView(context, exoPlayer, surfaceView)

  init {
    setupSurfaceWithCallback(exoPlayer)
    videoPlayer?.setDisplayAspectListener { mode -> container.setAspectMode(mode) }

    if (Build.VERSION.SDK_INT <= Build.VERSION_CODES.N_MR1) {
      // Avoid blank space instead of a video on Android versions below 8 by adjusting video's
      // z-layer within the Android view hierarchy:
      surfaceView.setZOrderMediaOverlay(true)
    }
  }

  private fun setupSurfaceWithCallback(exoPlayer: ExoPlayer) {
    surfaceView.holder.addCallback(
        object : SurfaceHolder.Callback {
          override fun surfaceCreated(holder: SurfaceHolder) {
            bindPlayerToSurface(exoPlayer, holder.surface)
            forceFirstFrameForAndroid9(exoPlayer)
          }

          override fun surfaceChanged(
              holder: SurfaceHolder,
              format: Int,
              width: Int,
              height: Int
          ) {}

          override fun surfaceDestroyed(holder: SurfaceHolder) {
            // Use clearVideoSurface to ensure we only unbind if this surface is currently
            // active.
            exoPlayer.clearVideoSurface(holder.surface)
          }
        })
  }

  /**
   * Full-viewport black container that sizes and centers the inner [SurfaceView] according to
   * the video's coded dimensions, pixel aspect ratio, and selected aspect mode.
   */
  private class LetterboxContainerView(
      context: Context,
      private val exoPlayer: ExoPlayer,
      private val childSurface: SurfaceView
  ) : FrameLayout(context) {
    private var aspectMode: String = "fit"
    private val videoSizeListener =
        object : Player.Listener {
          override fun onVideoSizeChanged(videoSize: VideoSize) {
            requestLayout()
            invalidate()
          }
        }

    init {
      setBackgroundColor(Color.BLACK)
      clipChildren = true
      clipToPadding = true
      addView(
          childSurface,
          LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.MATCH_PARENT, Gravity.CENTER))
      exoPlayer.addListener(videoSizeListener)
    }

    fun setAspectMode(mode: String?) {
      aspectMode = mode ?: "fit"
      requestLayout()
      invalidate()
    }

    fun detach() {
      exoPlayer.removeListener(videoSizeListener)
    }

    private fun containSize(w: Int, h: Int, ratio: Float): Pair<Int, Int> {
      return if (w.toFloat() / h.toFloat() > ratio) {
        Pair((h * ratio).roundToInt().coerceAtLeast(1), h)
      } else {
        Pair(w, (w / ratio).roundToInt().coerceAtLeast(1))
      }
    }

    override fun onMeasure(widthMeasureSpec: Int, heightMeasureSpec: Int) {
      val parentW = MeasureSpec.getSize(widthMeasureSpec)
      val parentH = MeasureSpec.getSize(heightMeasureSpec)
      if (parentW <= 0 || parentH <= 0) {
        super.onMeasure(widthMeasureSpec, heightMeasureSpec)
        return
      }
      val vs: VideoSize? = exoPlayer.videoSize
      val rawW = vs?.width ?: 0
      val rawH = vs?.height ?: 0
      val par = if ((vs?.pixelWidthHeightRatio ?: 0f) > 0f) vs!!.pixelWidthHeightRatio else 1f
      val nativeRatio =
          if (rawW > 0 && rawH > 0) (rawW * par) / rawH.toFloat() else (16f / 9f)
      val (childW, childH) =
          when (aspectMode) {
            "fill" -> Pair(parentW, parentH)
            "r16x9" -> containSize(parentW, parentH, 16f / 9f)
            "r4x3" -> containSize(parentW, parentH, 4f / 3f)
            "zoom" ->
                if (parentW.toFloat() / parentH.toFloat() < nativeRatio) {
                  Pair((parentH * nativeRatio).roundToInt().coerceAtLeast(1), parentH)
                } else {
                  Pair(parentW, (parentW / nativeRatio).roundToInt().coerceAtLeast(1))
                }
            "original" ->
                if (rawW > 0 && rawH > 0) {
                  val dispW = (rawW * par).roundToInt().coerceAtLeast(1)
                  val scale =
                      minOf(
                          1f,
                          parentW.toFloat() / dispW.toFloat(),
                          parentH.toFloat() / rawH.toFloat())
                  Pair(
                      (dispW * scale).roundToInt().coerceAtLeast(1),
                      (rawH * scale).roundToInt().coerceAtLeast(1))
                } else {
                  containSize(parentW, parentH, nativeRatio)
                }
            else -> containSize(parentW, parentH, nativeRatio)
          }
      childSurface.measure(
          MeasureSpec.makeMeasureSpec(childW, MeasureSpec.EXACTLY),
          MeasureSpec.makeMeasureSpec(childH, MeasureSpec.EXACTLY))
      setMeasuredDimension(parentW, parentH)
    }

    override fun onLayout(changed: Boolean, left: Int, top: Int, right: Int, bottom: Int) {
      val w = right - left
      val h = bottom - top
      val cw = childSurface.measuredWidth
      val ch = childSurface.measuredHeight
      val cl = (w - cw) / 2
      val ct = (h - ch) / 2
      childSurface.layout(cl, ct, cl + cw, ct + ch)
    }
  }

  /**
   * A custom SurfaceView that re-attaches the player surface when the view becomes visible again,
   * such as after returning from a full-screen route transition.
   */
  private class VideoSurfaceView(context: Context?, private val exoPlayer: ExoPlayer) :
      SurfaceView(context) {
    protected override fun onVisibilityChanged(changedView: View, visibility: Int) {
      super.onVisibilityChanged(changedView, visibility)
      // When the view becomes visible again, re-attach the current surface.
      if (visibility == VISIBLE && isShown) {
        bindPlayerToSurface(exoPlayer, holder.surface)
      }
    }
  }

  /**
   * Returns the view associated with this PlatformView.
   *
   * @return The full-viewport black container hosting the video [SurfaceView].
   */
  override fun getView(): View {
    return container
  }

  /** Disposes of the resources used by this PlatformView. */
  override fun dispose() {
    videoPlayer?.setDisplayAspectListener(null)
    container.detach()
    surfaceView.holder.surface.release()
  }

  private companion object {
    /** Binds the ExoPlayer to the provided surface. */
    fun bindPlayerToSurface(exoPlayer: ExoPlayer, surface: Surface) {
      if (surface.isValid) {
        exoPlayer.setVideoSurface(surface)
      }
    }

    /**
     * Workaround for a rendering bug on Android 9 (API 28) where the decoder does not flush its
     * output buffer when a new surface is attached while the player is paused.
     */
    fun forceFirstFrameForAndroid9(exoPlayer: ExoPlayer) {
      if (Build.VERSION.SDK_INT == Build.VERSION_CODES.P && !exoPlayer.playWhenReady) {
        val position = exoPlayer.currentPosition
        exoPlayer.seekTo(if (position == 0L) 1 else position)
      }
    }
  }
}
