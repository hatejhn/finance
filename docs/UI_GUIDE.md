# UI guide - Finance Tracker

This guide sets the look and behavior of every screen. The styles live in `src/FinanceTracker/wwwroot/app.css`. Pages use those classes; they do not add new colors, fonts or one-off inline styles (the only allowed inline style is the `--pct` variable on a progress bar).

## 1. Where the design comes from

The direction comes from the [Taste Labs](https://tastelabs.com/search) design corpus. The Taste Engine search was used to find fintech references; the extracted records used here come from the TasteLabs extraction of **ramp.com** (fintech, "Organize financial information on light backgrounds and reserve yellow accents for calls to action"), read from the [taste-library](https://github.com/MartinPuli/taste-library) index of TasteLabs extractions. Mercury was the second candidate; it was not used because its extraction is a dark marketing hero, and this app is a light, data-dense work tool.

What was taken from the Ramp extraction (`data/sections/ramp/*`), and how it was adapted:

| Extracted value | Used here as |
|---|---|
| Clean White `#FFFFFF` page background | `--bg`, cards, tables |
| Gray Light `#F4F2F0` card and section surface | `--surface-muted`: sidebar, stat cards, table headers |
| Charcoal Black `#1A1919` text | `--ink` |
| Featured Card Dark `#1F1F1D` | `--surface-dark`: the one headline card (Total balance) and the login side panel |
| Electric Blue `#0066FF` for links and highlights | `--blue`: links, focus ring, input focus |
| Neon Lime `#E4F222` and "solar" yellow primary CTA with charcoal text | `--lime`: the single primary button per view, and the headline number on the dark card |
| 12px radius on major containers | `--r-lg` |
| Section border `rgba(0,0,0,0.1)` 1px | `--line` |
| Toast shadow `rgba(0,0,0,0.1) 0 4px 12px` | `--shadow` |
| Inter (Ramp's licensed open font; Lausanne is proprietary and not used) | `--font` |
| "Separation through whitespace and subtle background shifts, no heavy dividers" | Stat cards have no border; lists use hairlines only |

These are adaptations, not copies: status colors (green, amber, red), tabular numbers, the sidebar and the forms are designed for this app.

## 2. Rules

1. **One primary (lime) button per view.** It is the main thing the page is for: "Record entry", "New transfer", "Add account", "Set budget", "Sign in". Everything else is `btn-secondary`, `btn-ghost` or `btn-danger`. While a `<Sheet>` is open it covers the page, so its save button is the primary (lime) action of that view.
2. **Money is always right-aligned and tabular** (`.num` in tables, `.tnum` elsewhere) and always formatted with `Fmt.Money` / `Fmt.SignedMoney`. Never call `ToString("C")`.
3. **Income is green, expense is red,** shown with `<StatusBadge Value="INCOME" />` and the `text-pos` / `text-neg` classes. Color is never the only signal: badges carry a word, amounts carry `+` or `−`.
4. **Budget status** uses the database label (`On Track`, `Near Limit`, `Over Limit`) from `vw_MonthlyBudgetStatus`, shown with `StatusBadge` and a `progress` bar with `StatusBadge.ProgressClass(status)`.
5. **Dates** use `Fmt.Date` (`Dec 17, 2026`). Month headings use `Fmt.MonthYear`.
6. **Every list has three states:** loading (`.skeleton` rows), empty (`<EmptyState>` with a next step), and data.
7. **Errors from SQL Server** arrive as `BusinessRuleException`. Show `ex.Message` as-is inside the form (`.alert alert--error`, `role="alert"`). Do not show a toast for a form error; the user needs to see it next to the fields.
8. **Success** shows a toast (`Toasts.Success("Expense saved")`) and closes the sheet, then the list reloads.
9. **Add/edit forms open in a `<Sheet>`** (right-side panel). Destructive actions ask first with `<ConfirmDialog>`.
10. **Buttons show progress:** disable the submit button while saving and show `<span class="spinner"></span>`.
11. **Accessibility:** every input has a visible `<label class="field__label" for=...>`; icon-only buttons have `aria-label`; tables use `<th scope="col">`; the page `<h1>` comes from `<PageHeader>`.
12. **Copy:** short, plain, sentence case. Buttons are verbs ("Save account", not "Submit"). No exclamation marks.

## 3. Building blocks

| Need | Use |
|---|---|
| Page title + actions | `<PageHeader Title Subtitle Eyebrow><Actions>…</Actions></PageHeader>` |
| Summary number | `.stat-card` (`.stat-card--feature` for the one headline number) with `__label`, `__value`, `__meta` |
| Content block | `.card`, `.card--muted`, `.card--flush` (for a table inside) |
| Grid | `.grid .grid-2/3/4`, `.grid-main-side` (2:1) |
| Table | `.table-wrap > table.table`; `.num` for money columns; `.cell-main` / `.cell-sub` for two-line cells |
| Form | `<EditForm class="form">`, `.form-row` (2 columns), `.field > .field__label + .input/.select/.textarea + .field__hint/.validation-message` |
| Amount input | `.input-affix > span.input-affix__prefix(₱) + input.input` (`.input-amount-lg` for the main amount) |
| Income/Expense switch | `.segmented` with `aria-pressed` buttons |
| Filters | `.toolbar` with `.field` items and `.toolbar__end` for actions |
| Month switch | `<MonthPicker Month Year OnChange>` |
| Side panel | `<Sheet Open Title OnClose><Body/><Footer/></Sheet>` |
| Confirm | `<ConfirmDialog Open Title Message ConfirmText Danger Busy Error OnConfirm OnCancel>` |
| Empty list | `<EmptyState Title Message IconName>…button…</EmptyState>` |
| Status pill | `<StatusBadge Value="…" />`, `.badge--info` for neutral tags |
| Icons | `<Icon Name="wallet" Size="20" />`; account type icon: `Icon.ForAccountType(type)` |
| Toast | inject `ToastService Toasts`; `Toasts.Success(...)` |

## 4. Page skeleton

```razor
@page "/accounts"
@attribute [Authorize]
@inject IAccountRepository Accounts
@inject CurrentAdmin CurrentAdmin
@inject ToastService Toasts

<PageTitle>Accounts · Finance Tracker</PageTitle>

<PageHeader Title="Accounts" Subtitle="Where your money is kept.">
    <Actions>
        <button class="btn btn-primary" @onclick="OpenAdd"><Icon Name="plus" Size="18" /> Add account</button>
    </Actions>
</PageHeader>

@if (rows is null) { /* skeleton */ }
else if (rows.Count == 0) { <EmptyState Title="No accounts yet" Message="Add your first account to start tracking." IconName="wallet" /> }
else { /* content */ }
```

## 5. Layout and breakpoints

- Desktop: 248px sidebar + content up to 1320px wide, 40px side padding.
- Below 1100px: 4-column grids become 2 columns, main/side grids stack.
- Below 860px: the sidebar becomes a top bar with a horizontally scrolling nav; 2- and 3-column grids stack.
- Below 560px: everything is one column; form rows stack.
