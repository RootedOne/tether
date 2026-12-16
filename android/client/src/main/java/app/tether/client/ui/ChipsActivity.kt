package app.tether.client.ui

import android.app.Activity
import android.app.AlertDialog
import android.content.Intent
import android.os.Bundle
import android.view.DragEvent
import android.view.Gravity
import android.view.View
import android.widget.LinearLayout
import android.widget.ScrollView
import app.tether.client.R
import app.tether.client.model.ChatCategory

/**
 * The Messages chips, arranged: All stays first; the rest are dragged into place (by the handle, or a long press). A category (built in) can be hidden or
 * shown again, never deleted; a folder of one's own can be edited or deleted. New folder at the end.
 */
class ChipsActivity : Activity() {
    private lateinit var box: LinearLayout

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        val root = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL; setBackgroundColor(col(R.color.background)) }
        val header = LinearLayout(this).apply { orientation = LinearLayout.HORIZONTAL; isBaselineAligned = false; gravity = Gravity.CENTER_VERTICAL; setPadding(dp(4), dp(10), dp(16), dp(4)) }
        header.addView(iconButton(R.drawable.ic_arrow_back, getString(R.string.back)) { finish() })
        header.addView(label(getString(R.string.chips_arrange), size = 19f, bold = true).apply { setPadding(dp(8), 0, dp(8), 0) }.weight())
        root.addView(header)
        box = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL; setPadding(dp(16), dp(4), dp(16), dp(24)) }
        root.addView(ScrollView(this).apply { addView(box) }, LinearLayout.LayoutParams(-1, 0, 1f))
        setContentView(root)
        fitSystemBars(root)
    }

    override fun onResume() { super.onResume(); render() }

    private fun categoryName(c: ChatCategory) = getString(when (c) {
        ChatCategory.PERSONAL -> R.string.chats_personal; ChatCategory.CODES -> R.string.chats_codes
        ChatCategory.BANKING -> R.string.chats_banking; ChatCategory.ADS -> R.string.chats_ads
        ChatCategory.OTHER -> R.string.chats_other
    })

    private fun render() {
        val sort = app.chatSort
        box.removeAllViews()
        box.addView(label(getString(R.string.chips_help), R.color.muted, 13f).apply { setPadding(dp(4), 0, dp(4), dp(10)) })
        val card = card()
        card.addView(row("all", getString(R.string.chats_all), getString(R.string.chips_all_note), false, movable = false))
        // The chips that move: dragged by their handle (or a long press on the row), dropped anywhere in this list.
        val list = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL }
        for (key in sort.chips()) {
            if (key.startsWith("c:")) {
                val c = ChatCategory.valueOf(key.substring(2))
                val hidden = c in sort.hidden
                list.addView(row(key, categoryName(c), getString(if (hidden) R.string.chips_hidden else R.string.chips_builtin), hidden, true,
                    iconButton(if (hidden) R.drawable.ic_visibility_off else R.drawable.ic_visibility,
                        getString(if (hidden) R.string.chip_show else R.string.chip_hide), if (hidden) R.color.muted else R.color.accent) {
                        sort.setHidden(c, !hidden); render() }))
            } else {
                val f = sort.folders.firstOrNull { "f:${it.id}" == key } ?: continue
                list.addView(row(key, f.name, getString(R.string.chips_folder), false, true,
                    iconButton(R.drawable.ic_edit, getString(R.string.folder_edit), R.color.text) {
                        startActivity(Intent(this, FolderActivity::class.java).putExtra(FolderActivity.EXTRA_ID, f.id)) },
                    iconButton(R.drawable.ic_delete, getString(R.string.folder_delete), R.color.bad) {
                        AlertDialog.Builder(this).setMessage(getString(R.string.folder_delete_confirm, f.name))
                            .setPositiveButton(R.string.delete) { _, _ -> sort.remove(f.id); render() }
                            .setNegativeButton(android.R.string.cancel, null).show()
                    }))
            }
        }
        list.setOnDragListener { _, e -> onDrag(list, e) }
        card.addView(list)
        box.addView(card)
        box.addView(button(getString(R.string.folder_new), Look.TONAL, iconId = R.drawable.ic_folder) {
            startActivity(Intent(this, FolderActivity::class.java)) })
    }

    /**
     * While a row is dragged it follows the finger: it takes the place of the row under it as soon as it passes that
     * row's middle; dropped (or let go anywhere), the new order is kept.
     */
    private fun onDrag(list: LinearLayout, e: DragEvent): Boolean {
        val dragged = e.localState as? View ?: return false
        when (e.action) {
            DragEvent.ACTION_DRAG_STARTED -> return true
            DragEvent.ACTION_DRAG_LOCATION -> {
                val from = list.indexOfChild(dragged)
                var to = (0 until list.childCount).firstOrNull { i -> list.getChildAt(i).let { e.y < it.top + it.height / 2 } } ?: list.childCount
                if (to > from) to--
                if (from >= 0 && to != from) { list.removeView(dragged); list.addView(dragged, to)
                    dragged.performHapticFeedback(android.view.HapticFeedbackConstants.CLOCK_TICK) }
            }
            DragEvent.ACTION_DRAG_ENDED -> {
                dragged.alpha = 1f
                save(list)
            }
        }
        return true
    }

    private fun save(list: LinearLayout) {
        val keys = (0 until list.childCount).mapNotNull { list.getChildAt(it).tag as? String }
        if (keys != app.chatSort.chips()) { app.chatSort.arrange(keys); render() }
    }

    /** Moves [key] by [by] places (TalkBack's "Move up" / "Move down"). */
    private fun moveBy(key: String, by: Int) {
        val k = app.chatSort.chips().toMutableList()
        val from = k.indexOf(key); val to = from + by
        if (from < 0 || to !in k.indices) return
        k.add(to, k.removeAt(from)); app.chatSort.arrange(k); render()
    }

    /** One chip: a line above it, its name and kind, its own buttons, then (when it moves) the drag handle. */
    private fun row(key: String, name: String, kind: String, dim: Boolean, movable: Boolean, vararg extra: View): View {
        val line = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL; isBaselineAligned = false; gravity = Gravity.CENTER_VERTICAL
            minimumHeight = dp(64)
            addView(LinearLayout(context).apply {
                orientation = LinearLayout.VERTICAL
                addView(label(name, if (dim) R.color.muted else R.color.text, 16f, bold = true).apply { setSingleLine()
                    ellipsize = android.text.TextUtils.TruncateAt.END; textDirection = View.TEXT_DIRECTION_FIRST_STRONG
                    textAlignment = View.TEXT_ALIGNMENT_VIEW_START })
                addView(label(kind, R.color.muted, 12f))
            }, LinearLayout.LayoutParams(0, -2, 1f))
            for (v in extra) addView(v)
        }
        val row = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL; tag = key
            setBackgroundColor(col(R.color.surface))
            if (key != "all") addView(View(context).apply { setBackgroundColor(android.content.res.ColorStateList.valueOf(col(R.color.muted)).withAlpha(0x40).defaultColor) },
                LinearLayout.LayoutParams(-1, dp(1)))
            addView(line)
            contentDescription = "$name, $kind"
        }
        if (!movable) return row
        fun startDrag(): Boolean {
            row.performHapticFeedback(android.view.HapticFeedbackConstants.LONG_PRESS)
            row.startDragAndDrop(null, View.DragShadowBuilder(row), row, 0)
            row.alpha = 0.25f
            return true
        }
        line.addView(android.widget.ImageView(this).apply {
            setImageDrawable(icon(R.drawable.ic_drag_handle, R.color.muted, 24)); scaleType = android.widget.ImageView.ScaleType.CENTER
            contentDescription = getString(R.string.chip_drag)
            // The handle drags at a touch; elsewhere on the row a long press does.
            setOnTouchListener { _, ev -> if (ev.actionMasked == android.view.MotionEvent.ACTION_DOWN) startDrag() else false }
        }, LinearLayout.LayoutParams(dp(48), dp(48)))
        row.setOnLongClickListener { startDrag() }
        // TalkBack cannot drag: "Move up" / "Move down" as actions of the row.
        row.accessibilityDelegate = object : View.AccessibilityDelegate() {
            override fun onInitializeAccessibilityNodeInfo(host: View, info: android.view.accessibility.AccessibilityNodeInfo) {
                super.onInitializeAccessibilityNodeInfo(host, info)
                info.addAction(android.view.accessibility.AccessibilityNodeInfo.AccessibilityAction(ACTION_UP, getString(R.string.chip_up)))
                info.addAction(android.view.accessibility.AccessibilityNodeInfo.AccessibilityAction(ACTION_DOWN, getString(R.string.chip_down)))
            }
            override fun performAccessibilityAction(host: View, action: Int, args: Bundle?): Boolean = when (action) {
                ACTION_UP -> { moveBy(key, -1); true }
                ACTION_DOWN -> { moveBy(key, 1); true }
                else -> super.performAccessibilityAction(host, action, args)
            }
        }
        return row
    }

    companion object { private const val ACTION_UP = 0x7f0f0001; private const val ACTION_DOWN = 0x7f0f0002 }
}
