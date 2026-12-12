using Avalonia;
using Avalonia.Controls.ApplicationLifetimes;
using Avalonia.Markup.Xaml;
using Avalonia.Platform;
using Avalonia.Styling;
using Avalonia.Platform.Storage;
using Avalonia.Threading;
using OfflinePDFConverter.Views;

namespace OfflinePDFConverter;

public partial class App : Application
{
    public override void Initialize()
    {
        AvaloniaXamlLoader.Load(this);
    }

    public override void OnFrameworkInitializationCompleted()
    {
        if (ApplicationLifetime is IClassicDesktopStyleApplicationLifetime desktop)
        {
            var isSystemDarkTheme = PlatformSettings?.GetColorValues().ThemeVariant
                                    == PlatformThemeVariant.Dark;
            RequestedThemeVariant = isSystemDarkTheme ? ThemeVariant.Dark : ThemeVariant.Light;
            var window = new MainWindow(isSystemDarkTheme);
            if (window.PillOptics is { } optics)
                foreach (var style in ButtonGlass.CreateStyles(optics))
                    Styles.Add(style);
            desktop.MainWindow = window;
            if (Program.GuiVerificationReport == null && desktop.Args?.FirstOrDefault() != "--verify-work")
            {
                desktop.ShutdownMode = Avalonia.Controls.ShutdownMode.OnMainWindowClose;
                string? pending = desktop.Args?.FirstOrDefault(IsPdf);
                static bool IsPdf(string? path) => path?.EndsWith(".pdf", StringComparison.OrdinalIgnoreCase) == true;
                bool ready = false;
                if (TryGetFeature(typeof(IActivatableLifetime)) is IActivatableLifetime activation)
                    activation.Activated += (_, args) =>
                    {
                        if (args is not FileActivatedEventArgs files) return;
                        var path = files.Files.Select(file => file.TryGetLocalPath()).FirstOrDefault(IsPdf);
                        if (path == null) return;
                        if (ready) Dispatcher.UIThread.Post(() => window.ShowEditor(path));
                        else pending = path;
                    };
                window.Opened += (_, _) =>
                {
                    if (ready) return;
                    ready = true;
                    if (pending != null) Dispatcher.UIThread.Post(() => window.ShowEditor(pending));
                };
            }
            if (desktop.Args is ["--verify-work", "save" or "restore", var testFolder])
            {
                window.Opened += (_, _) => Dispatcher.UIThread.Post(() =>
                {

                    try
                    {
                        window.VerifyWork(testFolder, desktop.Args[1] == "restore");
                        Console.WriteLine("Workspace " + desktop.Args[1] + " passed.");
                    }
                    catch (Exception ex) { Console.Error.WriteLine(ex); Environment.ExitCode = 1; }
                    finally { desktop.Shutdown(Environment.ExitCode); }
                });
            }
            if (Program.GuiVerificationReport is { } report)
            {
                // Keep the dispatcher alive until the verification report has been written after closing.
                desktop.ShutdownMode = Avalonia.Controls.ShutdownMode.OnExplicitShutdown;
                window.Opened += async (_, _) =>
                {
                    Program.GuiVerificationExitCode = await window.VerifyGuiAsync(report);
                    window.Close();
                    desktop.Shutdown(Program.GuiVerificationExitCode);
                };
            }
        }

        base.OnFrameworkInitializationCompleted();
    }
}
