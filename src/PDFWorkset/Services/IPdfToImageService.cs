using PDFWorkset.Models;

namespace PDFWorkset.Services;

public interface IPdfToImageService
{
    Task<ConversionResult> ConvertAsync(
        PdfToImageRequest request,
        IProgress<ConversionProgress> progress,
        CancellationToken cancellationToken);
}
