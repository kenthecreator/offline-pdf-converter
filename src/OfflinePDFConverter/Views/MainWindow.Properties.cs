using Avalonia;
using Avalonia.Controls;
using Avalonia.Interactivity;
using Avalonia.Layout;
using OfflinePDFConverter.Models;
using OfflinePDFConverter.Services;

namespace OfflinePDFConverter.Views;

public partial class MainWindow
{
    private readonly Dictionary<ConversionMode, OutputProperties> _properties = new();

    private async void OnEditProperties(object? sender, RoutedEventArgs e)
    {
        if (_conversionCts != null) return;
        var mode = _mode;
        var current = _properties.GetValueOrDefault(mode) ?? new OutputProperties();
        var result = await EditPropertiesAsync(this, current);
        if (result != null) ApplyProperties(mode, result);
    }

    private static async Task<OutputProperties?> EditPropertiesAsync(Window owner, OutputProperties current)
    {
        var panel = new StackPanel { Margin = new Thickness(22), Spacing = 8 };
        var dialog = new Window
        {
            Title = "PDFの文書情報", Width = 440, SizeToContent = SizeToContent.Height,
            CanResize = false, WindowStartupLocation = WindowStartupLocation.CenterOwner,
            Content = panel, RequestedThemeVariant = owner.ActualThemeVariant
        };
        panel.Children.Add(new TextBlock
        {
            Text = "入力した項目を、このモードで出力するすべてのPDFに適用します。空欄の項目は各処理の設定に従います。",
            TextWrapping = Avalonia.Media.TextWrapping.Wrap
        });
        TextBox Field(string label, string value)
        {
            var box = new TextBox { Text = value };
            Avalonia.Automation.AutomationProperties.SetName(box, label);
            panel.Children.Add(new TextBlock { Text = label });
            panel.Children.Add(box);
            return box;
        }
        var link = new CheckBox { Content = "出力ファイル名をタイトルに反映（拡張子を除く）", IsChecked = current.MatchFilename };
        panel.Children.Add(link);
        var title = Field("タイトル", current.Title);
        title.IsEnabled = !current.MatchFilename;
        title.Watermark = "自動反映をオフにすると入力できます";
        link.IsCheckedChanged += (_, _) => title.IsEnabled = link.IsChecked != true;
        var author = Field("作成者", current.Author);
        var subject = Field("件名", current.Subject);
        var keywords = Field("キーワード", current.Keywords);
        var reset = new Button { Content = "入力をクリア" };
        var cancel = new Button { Content = "キャンセル", IsCancel = true };
        var apply = new Button { Content = "適用", IsDefault = true };
        reset.Click += (_, _) => title.Text = author.Text = subject.Text = keywords.Text = "";
        cancel.Click += (_, _) => dialog.Close();
        static string Value(TextBox box) => box.Text?.Trim() ?? "";
        apply.Click += (_, _) => dialog.Close(new OutputProperties(Value(title), Value(author), Value(subject), Value(keywords), link.IsChecked == true));
        panel.Children.Add(new StackPanel
        {
            Orientation = Orientation.Horizontal, HorizontalAlignment = HorizontalAlignment.Right,
            Margin = new Thickness(0, 10, 0, 0), Spacing = 8, Children = { reset, cancel, apply }
        });
        return await dialog.ShowDialog<OutputProperties?>(owner);
    }

    private void ApplyProperties(ConversionMode mode, OutputProperties result)
    {
        _properties[mode] = result;
        var names = mode switch
        {
            ConversionMode.PdfTools => new[] { "EditProperties", "SplitProperties" },
            ConversionMode.Ocr => new[] { "OcrProperties" },
            _ => new[] { "ImageProperties" }
        };
        foreach (var name in names)
            Required<Button>(name).Content = result == new OutputProperties() ? "文書情報を編集" : "文書情報を編集（設定済み）";
    }
}
