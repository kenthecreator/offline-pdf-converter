using Avalonia;
using Avalonia.Controls;
using Avalonia.Controls.Templates;
using Avalonia.Layout;
using Avalonia.Media;
using Avalonia.Platform.Storage;
using OfflinePDFConverter.Models;
using OfflinePDFConverter.Services;
using System.Collections.ObjectModel;
using System.Text.Json;

namespace OfflinePDFConverter.Views;

public partial class MainWindow
{
    private sealed record SingleWork(string Source, long Modified, int[] Order, Dictionary<int,int> Angles,
        List<PdfTextEditDraft> Text, List<PdfShapeEditDraft> Shapes, OutputProperties Properties, int Index);
    private SingleWork? _singleWork;
    private bool _showingSingle;

    private IBrush PreviewBrush(string key) => (IBrush)Resources[key]!;

    private Button PreviewAction(string name, bool primary = false)
    {
        var button = new Button {
            Content = name, Margin = new Thickness(3), Padding = new Thickness(10, 4),
            CornerRadius = new CornerRadius(999), FontSize = 13,
            Background = PreviewBrush(primary ? "GlassAccentBrush" : "GlassButtonBrush"),
            BorderBrush = PreviewBrush(primary ? "AccentBorderBrush" : "ButtonBorderBrush"),
            BorderThickness = new Thickness(1),
            Foreground = PreviewBrush(primary ? "AccentTextBrush" : "TextPrimaryBrush")
        };
        if (primary) button.Classes.Add("start-glass");
        return button;
    }

    private Border PreviewCard(Control child) => new Border {
        Classes = { "glass-surface" }, Background = PreviewBrush("GlassPanelBrush"),
        BorderBrush = PreviewBrush("PanelBorderBrush"), BorderThickness = new Thickness(1),
        CornerRadius = new CornerRadius(18), Padding = new Thickness(4),
        ClipToBounds = true, Child = child
    };

    private async Task OpenDesktopEditorAsync(string? path)
    {
        if (_showingSingle || _conversionCts != null) return;
        _showingSingle = true;
        List<PdfPagePreviewItem>? pages = null;
        try
        {
            var draft = Path.Combine(WorkFolder, "Single-v6.json");
            var state = _singleWork;
            if (path == null && state == null)
            {
                var picker = new Window { Title = "単一PDF編集", Width = 380, SizeToContent = SizeToContent.Height,
                    WindowStartupLocation = WindowStartupLocation.CenterOwner };
                picker.Background = PreviewBrush("AppBackgroundBrush");
                var open = PreviewAction("PDFを開く…", true);
                var resume = PreviewAction("作業を開く");
                resume.IsEnabled = File.Exists(draft);
                open.Click += (_, _) => picker.Close(1);
                resume.Click += (_, _) => picker.Close(2);
                picker.Content = new StackPanel { Orientation = Orientation.Horizontal, Margin = new Thickness(24),
                    HorizontalAlignment = HorizontalAlignment.Center, Spacing = 12, Children = { open, resume } };
                var choice = await picker.ShowDialog<int>(this);
                if (choice == 0) return;
                if (choice == 2)
                    state = JsonSerializer.Deserialize<SingleWork>(File.ReadAllText(draft)) ?? throw new InvalidDataException();
                else
                {
                    var files = await StorageProvider.OpenFilePickerAsync(new FilePickerOpenOptions {
                        Title = "PDFを開く", FileTypeFilter = new[] { FilePickerFileTypes.Pdf } });
                    path = files.FirstOrDefault()?.TryGetLocalPath();
                    if (path == null) return;
                }
            }
            path = Path.GetFullPath(path ?? state!.Source);
            if (!File.Exists(path)) throw new FileNotFoundException("元のPDFが見つかりません。", path);
            var modified = File.GetLastWriteTimeUtc(path).Ticks;
            if (state != null && (state.Source != path || state.Modified != modified))
                throw new InvalidDataException("元のPDFが変更されています。");
            var passwords = new Dictionary<string,string>();
            if (RequiresPdfPassword(path))
            {
                var password = await PromptForPdfPasswordAsync(path);
                if (password == null) return;
                passwords[path] = password;
            }
            pages = await Task.Run(() => CreatePdfPagePreviews(new[] { path }, passwords, false, "", default));
            if (pages.Count == 0) throw new InvalidDataException("ページを表示できません。");
            state ??= new SingleWork(path, modified, Enumerable.Range(1, pages.Count).ToArray(),
                new(), new(), new(), new(), 0);
            var order = new ObservableCollection<PdfPagePreviewItem>(state.Order.Select(i => pages[i - 1]));
            var window = new Window { Title = $"{Path.GetFileName(path)} — {AppIdentity.WindowTitle}",
                Width = 1020, Height = 760, MinWidth = 780, MinHeight = 490, WindowStartupLocation = WindowStartupLocation.CenterOwner };
            window.Background = PreviewBrush("AppBackgroundBrush");
            var image = new Image { Stretch = Stretch.Uniform, Margin = new Thickness(16) };
            var notice = new TextBlock { Foreground = PreviewBrush("TextMutedBrush"), TextWrapping = TextWrapping.Wrap, Margin = new Thickness(10) };
            var list = new ListBox { ItemsSource = order, Width = 155, SelectionMode = SelectionMode.Multiple,
                Background = Brushes.Transparent, BorderThickness = new Thickness(0),
                ItemTemplate = new FuncDataTemplate<PdfPagePreviewItem>((item, _) =>
                    item is null ? null : new StackPanel { Children = {
                        new Image { Source = item.Thumbnail, Height = 108, Width = 112, Stretch = Stretch.Uniform },
                        new TextBlock { Text = $"元の {item.PageNumber} ページ", HorizontalAlignment = HorizontalAlignment.Center }
                    } }) };
            var bar = new WrapPanel();
            var tools = PreviewCard(bar);
            tools.Margin = new Thickness(0, 0, 0, 6);
            var rail = PreviewCard(list);
            var root = new DockPanel { Margin = new Thickness(8, 8, 8, 0) };
            DockPanel.SetDock(tools, Dock.Top);
            DockPanel.SetDock(notice, Dock.Bottom);
            DockPanel.SetDock(rail, Dock.Left);
            root.Children.Add(tools);
            root.Children.Add(notice);
            root.Children.Add(rail);
            root.Children.Add(image);
            window.Content = root;
            var undo = new Stack<string>();
            var redo = new Stack<string>();
            SingleWork Snapshot() => state with { Index = list.SelectedIndex, Order = order.Select(p => p.PageNumber).ToArray() };
            int[] Selected() => list.Selection.SelectedIndexes.OrderBy(i => i).ToArray();
            void Refresh()
            {
                if (list.SelectedItem is not PdfPagePreviewItem item) return;
                image.Source = item.Thumbnail;
                image.RenderTransform = new RotateTransform(state.Angles.GetValueOrDefault(item.PageNumber));
                notice.Text = $"{list.SelectedIndex + 1} / {order.Count} ページ  ·  {list.Selection.Count}ページ選択中  ·  文字 {state.Text.Count}件  図形 {state.Shapes.Count}件";
            }
            void Restore(Stack<string> from, Stack<string> to)
            {
                if (from.Count == 0) return;
                to.Push(JsonSerializer.Serialize(Snapshot()));
                state = JsonSerializer.Deserialize<SingleWork>(from.Pop())!;
                order.Clear();
                foreach (var n in state.Order) order.Add(pages[n-1]);
                list.SelectedIndex = state.Index;
                Refresh();
            }
            void Checkpoint()
            {
                undo.Push(JsonSerializer.Serialize(Snapshot()));
                redo.Clear();
            }
            bool busy = false;
            window.Closing += (_, e) => e.Cancel = busy;
            void Add(string name, Func<Task> action)
            {
                var button = PreviewAction(name, name == "別名で保存");
                button.Click += async (_, _) =>
                {
                    if (busy) return;
                    try { await action(); }
                    catch (Exception ex) { Program.TraceGuiVerification(ex.ToString()); notice.Text = FriendlyErrorFormatter.ToUserMessage(ex); }
                    finally { bar.IsEnabled = list.IsEnabled = true; busy = false; }
                };
                bar.Children.Add(button);
            }
            void Simple(string name, Action action) => Add(name, () => { action(); return Task.CompletedTask; });
            void Move(int delta)
            {
                var rows = Selected();
                if (rows.Length == 0 || rows[0] + delta < 0 || rows[^1] + delta >= order.Count) return;
                Checkpoint();
                list.Selection.Clear();
                foreach (var i in delta < 0 ? rows : rows.Reverse())
                    order.Move(i, i + delta);
                foreach (var i in rows) list.Selection.Select(i + delta);
                notice.Text = "ページ順を変更しました（未保存）";
            }
            Simple("通常版", () => { _singleWork = Snapshot(); window.Close(); });
            Simple("↑", () => Move(-1));
            Simple("↓", () => Move(1));
            Simple("削除", () => {
                var rows = Selected();
                if (rows.Length == 0 || rows.Length == order.Count) return;
                Checkpoint();
                list.Selection.Clear();
                foreach (var i in rows.Reverse()) order.RemoveAt(i);
                list.SelectedIndex = Math.Min(rows[0], order.Count - 1);
            });
            Simple("右回転", () => {
                var rows = Selected();
                if (rows.Length == 0) return;
                Checkpoint();
                foreach (var i in rows)
                {
                    var number = order[i].PageNumber;
                    state.Angles[number] = (state.Angles.GetValueOrDefault(number) + 90) % 360;
                }
                Refresh();
            });
            Simple("戻す", () => Restore(undo, redo));
            Simple("やり直す", () => Restore(redo, undo));
            Add("文字・図形", async () => {
                if (list.SelectedItem is not PdfPagePreviewItem item) return;
                Checkpoint();
                await OpenSimpleEditWindowAsync(item, window, state.Text, state.Shapes);
                Refresh();
            });
            Add("文書情報", async () => {
                if (await EditPropertiesAsync(window, state.Properties) is { } value)
                {
                    Checkpoint();
                    state = state with { Properties = value };
                }
            });
            Simple("作業を保存", () => {
                Directory.CreateDirectory(WorkFolder);
                var temp = draft + Guid.NewGuid().ToString("N");
                try { File.WriteAllText(temp, JsonSerializer.Serialize(Snapshot())); File.Move(temp, draft, true); }
                finally { if (File.Exists(temp)) File.Delete(temp); }
                notice.Text = "作業を保存しました";
            });
            async Task Export(bool single)
            {
                var rows = Selected();
                if (single && rows.Length == 0) return;
                var file = await window.StorageProvider.SaveFilePickerAsync(new FilePickerSaveOptions {
                    Title = "別名で保存", DefaultExtension = "pdf", FileTypeChoices = new[] { FilePickerFileTypes.Pdf },
                    SuggestedFileName = Path.GetFileNameWithoutExtension(path) + (single ? "-page.pdf" : "-edited.pdf") });
                if (file?.TryGetLocalPath() is not { } destination) return;
                if (File.GetLastWriteTimeUtc(path).Ticks != modified) throw new IOException("元のPDFが変更されています。");
                busy = true;
                bar.IsEnabled = list.IsEnabled = false;
                var request = MakeEditRequest(new[] { path }, destination, passwords, state.Text, state.Shapes)
                    with { PageOrder = single ? rows.Select(i => order[i].PageNumber).ToArray() : Snapshot().Order, Rotations = state.Angles };
                OutputProperties.Current.Value = state.Properties;
                var result = await _pdfDocumentService.SimpleEditAsync(request, new Progress<ConversionProgress>(), default);
                notice.Text = "保存しました  " + result.OutputPaths.Single();
            }
            Add("抽出", () => Export(true));
            Add("別名で保存", () => Export(false));
            list.SelectionChanged += (_, _) => Refresh();
            list.SelectedIndex = Math.Clamp(state.Index, 0, order.Count - 1);
            Refresh();
            await window.ShowDialog(this);
            _singleWork = Snapshot();
        }
        catch (Exception ex) { await ShowMessageAsync("PDF編集", FriendlyErrorFormatter.ToUserMessage(ex)); }
        finally { if (pages != null) DisposeOcrPages(pages); _showingSingle = false; }
    }
}
