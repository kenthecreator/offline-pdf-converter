using Avalonia;
using Avalonia.Controls;
using Avalonia.Input;
using Avalonia.Threading;
using OfflinePDFConverter.Models;

namespace OfflinePDFConverter.Views;

public partial class MainWindow
{
    private static readonly TimeSpan PdfPreviewHoldDelay = TimeSpan.FromMilliseconds(600);
    private Border _pdfPreviewHoldOverlay = null!;
    private Image _pdfPreviewHeldPage = null!;
    private IPointer? _pdfPreviewHoldPointer;
    private Image? _pdfPreviewHoldThumbnail;
    private Point _pdfPreviewHoldOrigin;
    private IDisposable? _pdfPreviewHoldTimer;

    private void BeginPdfPreviewHold(Image thumbnail, PdfPagePreviewItem page, PointerPressedEventArgs e)
    {
        if (_pdfPreviewHoldPointer != null ||
            e.Pointer.Type != PointerType.Mouse ||
            e.GetCurrentPoint(this).Properties.PointerUpdateKind != PointerUpdateKind.LeftButtonPressed)
        {
            return;
        }

        _pdfPreviewHoldPointer = e.Pointer;
        _pdfPreviewHoldThumbnail = thumbnail;
        _pdfPreviewHoldOrigin = e.GetPosition(this);
        e.Pointer.Capture(thumbnail);
        e.Handled = true;
        _pdfPreviewHoldTimer = DispatcherTimer.RunOnce(() =>
        {
            // The thumbnail already contains the full rendered page. Only the card scales it down.
            _pdfPreviewHeldPage.Source = page.Thumbnail;
            _pdfPreviewHoldOverlay.IsVisible = true;
        }, PdfPreviewHoldDelay);
    }

    private void OnPdfPreviewImagePointerMoved(object? sender, PointerEventArgs e)
    {
        Vector movement = e.GetPosition(this) - _pdfPreviewHoldOrigin;
        if (e.Pointer == _pdfPreviewHoldPointer && !_pdfPreviewHoldOverlay.IsVisible &&
            movement.Length > DragActivationDistance)
        {
            EndPdfPreviewHold();
        }
    }

    private void OnPdfPreviewImagePointerReleased(object? sender, PointerReleasedEventArgs e)
    {
        if (e.Pointer == _pdfPreviewHoldPointer && !e.GetCurrentPoint(this).Properties.IsLeftButtonPressed)
        {
            EndPdfPreviewHold();
            e.Handled = true;
        }
    }

    private void OnPdfPreviewImagePointerCaptureLost(object? sender, PointerCaptureLostEventArgs e)
    {
        if (e.Pointer == _pdfPreviewHoldPointer && sender == _pdfPreviewHoldThumbnail)
            EndPdfPreviewHold();
    }

    private void EndPdfPreviewHold()
    {
        if (_pdfPreviewHoldPointer is not { } pointer)
            return;

        var thumbnail = _pdfPreviewHoldThumbnail;
        _pdfPreviewHoldPointer = null;
        _pdfPreviewHoldThumbnail = null;
        _pdfPreviewHoldTimer?.Dispose();
        _pdfPreviewHoldTimer = null;
        _pdfPreviewHoldOverlay.IsVisible = false;
        _pdfPreviewHeldPage.Source = null;
        if (pointer.Captured == thumbnail)
            pointer.Capture(null);
    }
}
