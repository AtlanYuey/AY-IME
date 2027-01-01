package com.atlanyuey.ayime.ui

import androidx.annotation.DrawableRes
import androidx.compose.animation.animateContentSize
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ColumnScope
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.RowScope
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.navigationBars
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.layout.windowInsetsBottomHeight
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.selection.selectable
import androidx.compose.foundation.selection.toggleable
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.ExperimentalMaterial3ExpressiveApi
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.LargeFlexibleTopAppBar
import androidx.compose.material3.LoadingIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Scaffold
import androidx.compose.material3.SegmentedButton
import androidx.compose.material3.SegmentedButtonDefaults
import androidx.compose.material3.SingleChoiceSegmentedButtonRow
import androidx.compose.material3.Slider
import androidx.compose.material3.SliderDefaults
import androidx.compose.material3.Surface
import androidx.compose.material3.Switch
import androidx.compose.material3.SwitchDefaults
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.TextField
import androidx.compose.material3.TextFieldDefaults
import androidx.compose.material3.TopAppBarDefaults
import androidx.compose.material3.rememberTopAppBarState
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Shape
import androidx.compose.ui.input.nestedscroll.nestedScroll
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.VisualTransformation
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import com.atlanyuey.ayime.R

/** A page with a large title that shrinks when it scrolls. On a tablet the lists stay as narrow as on a phone. */
@OptIn(ExperimentalMaterial3Api::class, ExperimentalMaterial3ExpressiveApi::class)
@Composable
fun Page(title: String, back: (() -> Unit)?, actions: @Composable RowScope.() -> Unit = {}, content: @Composable ColumnScope.() -> Unit) {
    val scroll = TopAppBarDefaults.exitUntilCollapsedScrollBehavior(rememberTopAppBarState())
    Frame(title, back, actions, scroll) { inner ->
        Column(
            Modifier.fillMaxSize().padding(inner).imePadding().verticalScroll(rememberScrollState()),
            horizontalAlignment = Alignment.CenterHorizontally,
        ) {
            Column(Modifier.widthIn(max = 640.dp).fillMaxWidth().padding(horizontal = 16.dp), verticalArrangement = Arrangement.spacedBy(20.dp)) {
                Spacer(Modifier.height(0.dp))   // the distance to the title, which scrolls away
                content()
                Spacer(Modifier.windowInsetsBottomHeight(WindowInsets.navigationBars).padding(bottom = 24.dp))
            }
        }
    }
}

@OptIn(ExperimentalMaterial3Api::class, ExperimentalMaterial3ExpressiveApi::class)
@Composable
fun Frame(
    title: String, back: (() -> Unit)?, actions: @Composable RowScope.() -> Unit = {},
    scroll: androidx.compose.material3.TopAppBarScrollBehavior = TopAppBarDefaults.exitUntilCollapsedScrollBehavior(rememberTopAppBarState()),
    content: @Composable (PaddingValues) -> Unit,
) = Scaffold(
    modifier = Modifier.nestedScroll(scroll.nestedScrollConnection),
    containerColor = MaterialTheme.colorScheme.background,
    contentWindowInsets = WindowInsets(0),
    topBar = {
        LargeFlexibleTopAppBar(
            title = { Text(title, maxLines = 1, overflow = TextOverflow.Ellipsis) },
            navigationIcon = { if (back != null) IconButton(back) { Sign(R.drawable.ic_left, "返回") } },
            actions = actions,
            scrollBehavior = scroll,
            // Without the arrow there is nothing above the title but air.
            collapsedHeight = if (back == null) 48.dp else TopAppBarDefaults.LargeAppBarCollapsedHeight,
            expandedHeight = if (back == null) 96.dp else TopAppBarDefaults.LargeFlexibleAppBarWithoutSubtitleExpandedHeight,
            colors = TopAppBarDefaults.topAppBarColors(
                containerColor = MaterialTheme.colorScheme.background, scrolledContainerColor = MaterialTheme.colorScheme.background,
            ),
        )
    },
    content = content,
)

@Composable
fun Sign(@DrawableRes icon: Int, name: String? = null, modifier: Modifier = Modifier, tint: Color = androidx.compose.material3.LocalContentColor.current) =
    Icon(painterResource(icon), name, modifier, tint)

// ---- groups of rows

class Rows {
    internal val all = ArrayList<@Composable () -> Unit>()
    fun row(content: @Composable () -> Unit) { all += content }
}

private fun segment(i: Int, count: Int): Shape {
    val top = if (i == 0) 22.dp else 5.dp
    val bottom = if (i == count - 1) 22.dp else 5.dp
    return RoundedCornerShape(top, top, bottom, bottom)
}

/** Rows that belong together, with a title above and an explanation below. */
@Composable
fun Group(title: String? = null, note: String? = null, warning: String? = null, modifier: Modifier = Modifier, build: Rows.() -> Unit) {
    val rows = Rows().apply(build).all
    Column(modifier.fillMaxWidth().animateContentSize(MaterialTheme.motionScheme.defaultSpatialSpec())) {
        if (title != null) Text(
            title, Modifier.padding(start = 12.dp, bottom = 8.dp).semantics { heading() },
            color = MaterialTheme.colorScheme.primary, style = MaterialTheme.typography.titleSmall,
        )
        Column(verticalArrangement = Arrangement.spacedBy(2.dp)) {
            rows.forEachIndexed { i, row ->
                Surface(Modifier.fillMaxWidth(), segment(i, rows.size), MaterialTheme.colorScheme.surfaceBright) { row() }
            }
        }
        if (warning != null) Warning(warning, Modifier.padding(start = 12.dp, end = 12.dp, top = 10.dp))
        if (note != null) Note(note, Modifier.padding(start = 12.dp, end = 12.dp, top = 8.dp))
    }
}

@Composable
fun Note(text: String, modifier: Modifier = Modifier) =
    Text(text, modifier, MaterialTheme.colorScheme.onSurfaceVariant, style = MaterialTheme.typography.bodySmall)

@Composable
fun Warning(text: String, modifier: Modifier = Modifier) = Row(modifier, Arrangement.spacedBy(8.dp)) {
    Sign(R.drawable.ic_warning, null, Modifier.size(16.dp), Hue.warning)
    Text(text, color = Hue.warning, style = MaterialTheme.typography.bodySmall)
}

/** A white sign on a round field of colour. */
@Composable
fun Badge(@DrawableRes icon: Int, color: Color, size: Dp = 38.dp) = Box(Modifier.size(size).clip(CircleShape).background(color), Alignment.Center) {
    Sign(icon, null, Modifier.size(size * 0.52f), Color.White)
}

@Composable
private fun Base(modifier: Modifier, lead: (@Composable () -> Unit)?, body: @Composable ColumnScope.() -> Unit, trail: (@Composable RowScope.() -> Unit)?) = Row(
    modifier.fillMaxWidth().heightIn(min = 60.dp).padding(horizontal = 16.dp, vertical = 10.dp),
    Arrangement.spacedBy(14.dp), Alignment.CenterVertically,
) {
    lead?.invoke()
    Column(Modifier.weight(1f), content = body)
    trail?.invoke(this)
}

@Composable
private fun Texts(title: String, detail: String?, color: Color = Color.Unspecified, warns: Boolean = false, lines: Int = 3) {
    Text(title, color = color, style = MaterialTheme.typography.bodyLarge)
    if (!detail.isNullOrEmpty()) Text(
        detail, color = if (warns) Hue.warning else MaterialTheme.colorScheme.onSurfaceVariant,
        style = MaterialTheme.typography.bodySmall, maxLines = lines, overflow = TextOverflow.Ellipsis,
    )
}

/** A row that shows something, or leads somewhere ([onClick]). */
@Composable
fun Item(
    title: String, detail: String? = null, value: String? = null, lead: (@Composable () -> Unit)? = null, enabled: Boolean = true,
    color: Color = Color.Unspecified, warns: Boolean = false, lines: Int = 3, busy: Boolean = false, trail: (@Composable RowScope.() -> Unit)? = null,
    onClick: (() -> Unit)? = null,
) = Base(
    Modifier.then(if (onClick != null) Modifier.clickable(enabled, role = Role.Button, onClick = onClick) else Modifier).alpha(if (enabled) 1f else 0.45f),
    lead, { Texts(title, detail, color, warns, lines) },
    {
        if (value != null) Text(
            value, Modifier.widthIn(max = 190.dp), MaterialTheme.colorScheme.onSurfaceVariant,
            style = MaterialTheme.typography.bodyMedium, maxLines = 2, overflow = TextOverflow.Ellipsis,
        )
        if (busy) Busy()
        trail?.invoke(this)
    },
)

/** A row that leads to another page. */
@Composable
fun Link(title: String, @DrawableRes icon: Int, color: Color, value: String? = null, detail: String? = null, onClick: () -> Unit) =
    Item(title, detail, value, { Badge(icon, color) }, onClick = onClick)

/** A row that does something when it is touched. */
@Composable
fun Act(title: String, enabled: Boolean = true, dangerous: Boolean = false, busy: Boolean = false, @DrawableRes icon: Int? = null, onClick: () -> Unit) {
    val color = if (dangerous) MaterialTheme.colorScheme.error else MaterialTheme.colorScheme.primary
    Item(title, color = color, enabled = enabled, busy = busy, lead = icon?.let { { Sign(it, null, Modifier.size(22.dp), color) } }, onClick = onClick)
}

@OptIn(ExperimentalMaterial3ExpressiveApi::class)
@Composable
fun Busy(size: Dp = 28.dp) = LoadingIndicator(Modifier.size(size), MaterialTheme.colorScheme.primary)

@Composable
fun Toggle(title: String, on: Boolean, detail: String? = null, enabled: Boolean = true, mono: Boolean = false, change: (Boolean) -> Unit) = Base(
    Modifier.toggleable(value = on, enabled = enabled, role = Role.Switch, onValueChange = change).alpha(if (enabled) 1f else 0.45f), null,
    { if (mono) Text(title, style = MaterialTheme.typography.bodyLarge.copy(fontFamily = androidx.compose.ui.text.font.FontFamily.Monospace)) else Texts(title, detail, lines = 6) },
    {
        Switch(on, null, enabled = enabled, thumbContent = if (on) {
            { Sign(R.drawable.ic_check, null, Modifier.size(SwitchDefaults.IconSize)) }
        } else null)
    },
)

/** One of several, each in a row of its own. */
@Composable
fun Choice(title: String, selected: Boolean, detail: String? = null, lead: (@Composable () -> Unit)? = null, body: (@Composable ColumnScope.() -> Unit)? = null, trail: (@Composable RowScope.() -> Unit)? = null, choose: () -> Unit) = Base(
    Modifier.selectable(selected, role = Role.RadioButton, onClick = choose), lead,
    { Texts(title, detail); body?.invoke(this) },
    {
        if (selected) Sign(R.drawable.ic_check, null, Modifier.size(22.dp), MaterialTheme.colorScheme.primary)
        trail?.invoke(this)
    },
)

/** One of a few, side by side. */
@Composable
fun <T> Segments(title: String?, all: List<Pair<T, String>>, now: T, change: (T) -> Unit) = Column(Modifier.padding(16.dp, 12.dp), Arrangement.spacedBy(10.dp)) {
    if (title != null) Text(title, style = MaterialTheme.typography.bodyLarge)
    SingleChoiceSegmentedButtonRow(Modifier.fillMaxWidth()) {
        all.forEachIndexed { i, (value, name) ->
            SegmentedButton(value == now, { change(value) }, SegmentedButtonDefaults.itemShape(i, all.size)) { Text(name, maxLines = 1) }
        }
    }
}

@Composable
fun Dial(title: String, value: String, now: Float, range: ClosedFloatingPointRange<Float>, steps: Int, change: (Float) -> Unit) = Column(Modifier.padding(16.dp, 12.dp)) {
    Row(Modifier.fillMaxWidth()) {
        Text(title, Modifier.weight(1f), style = MaterialTheme.typography.bodyLarge)
        Text(value, color = MaterialTheme.colorScheme.onSurfaceVariant, style = MaterialTheme.typography.bodyMedium)
    }
    Slider(
        value = now, onValueChange = change, valueRange = range, steps = steps,
        colors = SliderDefaults.colors(activeTickColor = Color.Transparent, inactiveTickColor = Color.Transparent),
    )
}

/** A text field that fills a row. */
@Composable
fun Entry(
    text: String, label: String, change: (String) -> Unit, modifier: Modifier = Modifier, hint: String? = null, lines: Int = 1,
    options: KeyboardOptions = KeyboardOptions.Default, actions: KeyboardActions = KeyboardActions.Default,
    hides: VisualTransformation = VisualTransformation.None, style: TextStyle = androidx.compose.material3.LocalTextStyle.current, trail: (@Composable () -> Unit)? = null,
) = TextField(
    text, change, modifier.fillMaxWidth(), label = { Text(label) }, placeholder = hint?.let { { Text(it) } }, singleLine = lines == 1, maxLines = lines,
    keyboardOptions = options, keyboardActions = actions, visualTransformation = hides, textStyle = style, trailingIcon = trail,
    colors = TextFieldDefaults.colors(
        focusedContainerColor = Color.Transparent, unfocusedContainerColor = Color.Transparent, disabledContainerColor = Color.Transparent,
        focusedIndicatorColor = Color.Transparent, unfocusedIndicatorColor = Color.Transparent, disabledIndicatorColor = Color.Transparent,
    ),
)

/** Asks before something that cannot be taken back. */
@Composable
fun Confirm(title: String, text: String, action: String, dismiss: () -> Unit, dangerous: Boolean = true, confirm: () -> Unit) = AlertDialog(
    onDismissRequest = dismiss,
    title = { Text(title) },
    text = { Text(text) },
    confirmButton = {
        TextButton({ dismiss(); confirm() }) {
            Text(action, color = if (dangerous) MaterialTheme.colorScheme.error else Color.Unspecified, fontWeight = FontWeight.SemiBold)
        }
    },
    dismissButton = { TextButton(dismiss) { Text("取消") } },
)

/** What a page is about, when there is nothing on it yet. */
@Composable
fun Intro(title: String, text: String, picture: @Composable () -> Unit) = Column(
    Modifier.fillMaxWidth().padding(24.dp, 28.dp), Arrangement.spacedBy(14.dp), Alignment.CenterHorizontally,
) {
    picture()
    Text(title, style = MaterialTheme.typography.titleLarge, fontWeight = FontWeight.SemiBold)
    Text(text, color = MaterialTheme.colorScheme.onSurfaceVariant, style = MaterialTheme.typography.bodyMedium, textAlign = androidx.compose.ui.text.style.TextAlign.Center)
}
