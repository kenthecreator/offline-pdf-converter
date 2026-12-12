using PDFWorkset.Models;

namespace PDFWorkset.Services;

public interface IPdfTextExtractionService
{
    Task<ConversionResult> ExtractAsync(
        PdfTextExtractionRequest request,
        IProgress<ConversionProgress> progress,
        CancellationToken cancellationToken);
}
