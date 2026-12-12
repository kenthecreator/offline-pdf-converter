using System.Text.Json;
using Avalonia;
using Avalonia.Controls;
using Avalonia.Input;
using Avalonia.Interactivity;
using Avalonia.Layout;
using PDFWorkset.Models;
using PDFWorkset.Services;

namespace PDFWorkset.Views;

public partial class MainWindow
{
    private static readonly string[] DraftFields = {
        "PdfPageRangeTextBox", "PdfOutputFolderTextBox", "PdfOutputBaseNameTextBox",
        "ImageOutputPdfTextBox", "ImageOutputBaseNameTextBox", "PdfToolOutputPdfTextBox",
        "PdfToolOutputPdfBaseNameTextBox", "PdfToolOutputFolderTextBox", "PdfToolOutputBaseNameTextBox",
        "PdfPageSelectionTextBox", "OcrPagesTextBox", "OcrOutputFolderTextBox"
    };
    private static readonly string[] LanguageButtons = {
        "OcrHorizontalChoice", "OcrVerticalChoice", "OcrEnglishChoice", "OcrMixedChoice"
    };
    private static readonly string[] DraftLists = { "PdfFilesList", "PdfToolFilesList", "ImageFilesList", "OcrFilesList" };
    private sealed record WorkSession(ConversionMode Mode, string[] Pdfs, string[] Images,
        Dictionary<string, int[]> Selection, Dictionary<string, string> Fields,
        int Operation, int Format, int Dpi, int PageMode, bool Margin, string Language,
        bool PdfList, bool OcrList, Dictionary<ConversionMode, OutputProperties> Properties,
        PdfTextEditDraft[] Text, PdfShapeEditDraft[] Shapes);

    private string? _testWorkPath;
    private static string WorkFolder => WorkDirectory.Value;
    private static readonly Lazy<string> WorkDirectory = new(() =>
    {
        var root = OperatingSystem.IsMacOS()
            ? Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.UserProfile), "Library", "Application Support")
            : Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData);
        var folder = Path.Combine(root, "PDF Workset");
        foreach (var name in new[] { "Workspace-v6.json", "Single-v6.json" })
        {
            var source = Path.Combine(root, "Offline PDF Converter", name);
            var target = Path.Combine(folder, name);
            if (!File.Exists(source) || File.Exists(target)) continue;
            try
            {
                Directory.CreateDirectory(folder);
                File.Copy(source, target, overwrite: false);
            }
            catch (Exception ex) when (ex is IOException or UnauthorizedAccessException)
            {
                System.Diagnostics.Trace.WriteLine(ex.Message);
            }
        }
        return folder;
    });
    private string SessionPath => _testWorkPath ?? Path.Combine(WorkFolder, "Workspace-v6.json");
    private bool _loadingWork;
    private string? _lastWork;

    private string CaptureWork() => JsonSerializer.Serialize(new WorkSession(_mode,
        _pdfFiles.Select(f => f.Path).ToArray(), _imageFiles.Select(f => f.Path).ToArray(),
        DraftLists.ToDictionary(name => name, name => {
            var list = Required<ListBox>(name);
            return list.SelectedItems!.Cast<FileItem>().Select(item => list.Items.IndexOf(item)).ToArray();
        }), DraftFields.ToDictionary(name => name, name => Required<TextBox>(name).Text ?? ""),
        _pdfToolOperationCombo.SelectedIndex, Required<ComboBox>("PdfFormatCombo").SelectedIndex,
        _pdfDpiIndex, _imagePageModeCombo.SelectedIndex, _imageMarginCheckBox.IsChecked == true,
        LanguageButtons.FirstOrDefault(name => Required<RadioButton>(name).IsChecked == true) ?? LanguageButtons[0],
        _isPdfPreviewListView, _isOcrPreviewListView, _properties, _pdfTextEdits.ToArray(), _pdfShapeEdits.ToArray()));

    private void OnWorkKey(object? sender, KeyEventArgs e)
    {
        if (e.Key != Key.S || e.KeyModifiers != (OperatingSystem.IsMacOS() ? KeyModifiers.Meta : KeyModifiers.Control) || !IsActive) return;
        e.Handled = true;
        OnSaveWork(sender, e);
    }

    private async void OnSaveWork(object? sender, RoutedEventArgs e)
    {
        if (_conversionCts != null || _loadingWork) return;
        try
        {
            var data = CaptureWork();
            var path = SessionPath;
            Directory.CreateDirectory(Path.GetDirectoryName(path)!);
            var temp = path + "." + Guid.NewGuid().ToString("N");
            try
            {
                var options = new FileStreamOptions { Mode = FileMode.CreateNew, Access = FileAccess.Write };
                if (!OperatingSystem.IsWindows()) options.UnixCreateMode = UnixFileMode.UserRead | UnixFileMode.UserWrite;
                using (var stream = new FileStream(temp, options))
                using (var writer = new StreamWriter(stream)) writer.Write(data);
                File.Move(temp, path, true);
            }
            finally { if (File.Exists(temp)) File.Delete(temp); }
            _lastWork = data;
            SetStatus($"通常画面の作業を保存しました（{DateTime.Now:HH:mm}）");
        }
        catch (Exception ex) { await ShowMessageAsync("作業を保存できませんでした", ex.Message); }
    }

    private async void OnOpenWork(object? sender, RoutedEventArgs e)
    {
        if (_conversionCts != null || _loadingWork) return;
        _loadingWork = true;
        try
        {
            if (!File.Exists(SessionPath)) { await ShowMessageAsync("作業を開く", "通常画面の作業はまだ保存されていません。"); return; }
            var work = JsonSerializer.Deserialize<WorkSession>(File.ReadAllText(SessionPath)) ?? throw new InvalidDataException();
            var missing = work.Pdfs.Concat(work.Images).Where(path => !File.Exists(path)).ToArray();
            if (missing.Length > 0)
            {
                await ShowMessageAsync("元ファイルが見つかりません", string.Join("\n", missing.Take(5)));
                return;
            }
            if (_lastWork != CaptureWork())
            {
                var dialog = new Window { Title = "作業を開く", Width = 400, SizeToContent = SizeToContent.Height,
                    WindowStartupLocation = WindowStartupLocation.CenterOwner };
                var cancel = new Button { Content = "キャンセル", IsCancel = true };
                var resume = new Button { Content = "保存した作業を開く" };
                cancel.Click += (_, _) => dialog.Close(false);
                resume.Click += (_, _) => dialog.Close(true);
                dialog.Content = new StackPanel { Margin = new Thickness(20), Spacing = 16,
                    Children = { new TextBlock { Text = "現在の一覧と設定を保存した内容に置き換えます。" },
                        new StackPanel { Orientation = Orientation.Horizontal, Spacing = 10, Children = { cancel, resume } } } };
                if (!await dialog.ShowDialog<bool>(this)) return;
            }
            var passwords = new Dictionary<string,string>(StringComparer.OrdinalIgnoreCase);
            foreach (var path in work.Pdfs.Distinct())
            {
                if (!RequiresPdfPassword(path)) continue;
                var password = await PromptForPdfPasswordAsync(path);
                if (password == null) return;
                passwords[path] = password;
            }
            RestoreWork(work, passwords);
            _lastWork = CaptureWork();
            SetStatus($"作業を再開しました（PDF {work.Pdfs.Length}件・画像 {work.Images.Length}件）");
        }
        catch (Exception ex) { await ShowMessageAsync("作業を開けませんでした", ex.Message); }
        finally { _loadingWork = false; }
    }

    private void RestoreWork(WorkSession work, Dictionary<string,string> passwords)
    {
        if (!Enum.IsDefined(work.Mode) || !LanguageButtons.Contains(work.Language) ||
            !DraftFields.All(work.Fields.ContainsKey) || !DraftLists.All(work.Selection.ContainsKey) ||
            work.Properties == null || work.Text == null || work.Shapes == null)
            throw new InvalidDataException("保存した作業を読み取れません。");
        CancelOcrPreview();
        _previewCts?.Cancel();
        _ocrOutputPaths.Clear();
        _pdfPasswords.Clear();
        foreach (var pair in passwords) _pdfPasswords[pair.Key] = pair.Value;
        _pdfFiles.Clear();
        _imageFiles.Clear();
        foreach (var path in work.Pdfs) _pdfFiles.Add(new FileItem(path));
        foreach (var path in work.Images) _imageFiles.Add(new FileItem(path));
        _pdfToolOperationCombo.SelectedIndex = work.Operation;
        Required<ComboBox>("PdfFormatCombo").SelectedIndex = work.Format;
        SetPdfDpiIndex(work.Dpi);
        _imagePageModeCombo.SelectedIndex = work.PageMode;
        _imageMarginCheckBox.IsChecked = work.Margin;
        Required<RadioButton>(work.Language).IsChecked = true;
        foreach (var name in DraftFields) Required<TextBox>(name).Text = work.Fields[name];
        _pdfTextEdits.Clear();
        _pdfTextEdits.AddRange(work.Text);
        _pdfShapeEdits.Clear();
        _pdfShapeEdits.AddRange(work.Shapes);
        _properties.Clear();
        foreach (var mode in new[] { ConversionMode.PdfTools, ConversionMode.ImageToPdf, ConversionMode.Ocr })
            ApplyProperties(mode, work.Properties.GetValueOrDefault(mode) ?? new OutputProperties());
        foreach (var name in DraftLists)
        {
            var list = Required<ListBox>(name);
            list.SelectedItems!.Clear();
            foreach (var index in work.Selection[name])
                if (index >= 0 && index < list.Items.Count) list.SelectedItems.Add(list.Items[index]);
        }
        _isPdfPreviewListView = work.PdfList;
        _isOcrPreviewListView = work.OcrList;
        UpdatePdfPreviewDisplay();
        UpdateOcrPreviewDisplay();
        SetMode(work.Mode);
    }

    internal void VerifyWork(string folder, bool restore)
    {
        _testWorkPath = Path.Combine(folder, "test-session.json");
        var first = Path.Combine(folder, "first.pdf");
        var second = Path.Combine(folder, "second.pdf");
        var image = Path.Combine(folder, "image.png");
        if (!restore)
        {
            using (var pdf = new PdfSharp.Pdf.PdfDocument())
            {
                pdf.AddPage();
                pdf.Save(first);
            }
            File.Copy(first, second);
            using (var input = typeof(MainWindow).Assembly.GetManifestResourceStream("PDFWorkset.OcrSelfTest.png")!)
            using (var output = File.Create(image)) input.CopyTo(output);
            SetMode(ConversionMode.ImageToPdf);
            _pdfFiles.Add(new FileItem(second));
            _pdfFiles.Add(new FileItem(first));
            _imageFiles.Add(new FileItem(image));
            _pdfToolFilesList.SelectedIndex = 1;
            _imageFilesList.SelectedIndex = 0;
            _pdfToolOperationCombo.SelectedIndex = 3;
            _pdfPageSelectionTextBox.Text = "1";
            _imageOutputBaseNameTextBox.Text = "試作";
            Required<TextBox>("OcrPagesTextBox").Text = "1";
            Required<RadioButton>("OcrEnglishChoice").IsChecked = true;
            ApplyProperties(ConversionMode.Ocr, new OutputProperties(Author: "検証用"));
            _pdfTextEdits.Add(new PdfTextEditDraft { Text = "見本", PageNumber = 1 });
            _pdfShapeEdits.Add(new PdfShapeEditDraft { ShapeType = "Ellipse", PageNumber = 1 });
            OnSaveWork(null, new RoutedEventArgs());
            _imageOutputBaseNameTextBox.Text = "作業再開";
            OnSaveWork(null, new RoutedEventArgs());
            return;
        }
        OnOpenWork(null, new RoutedEventArgs());
        if (_mode != ConversionMode.ImageToPdf || _pdfFiles.Count != 2 ||
            _pdfFiles[0].Path != second || _pdfFiles[1].Path != first ||
            _imageFiles.Single().Path != image || _pdfToolFilesList.SelectedIndex != 1 ||
            _imageFilesList.SelectedIndex != 0 || _pdfPageSelectionTextBox.Text != "1" ||
            _imageOutputBaseNameTextBox.Text != "作業再開" || _pdfToolOperationCombo.SelectedIndex != 3 ||
            Required<RadioButton>("OcrEnglishChoice").IsChecked != true ||
            _properties[ConversionMode.Ocr].Author != "検証用" ||
            _pdfTextEdits.Single().Text != "見本" || _pdfShapeEdits.Single().ShapeType != "Ellipse")
            throw new InvalidDataException("Workspace round trip failed");
    }
}
