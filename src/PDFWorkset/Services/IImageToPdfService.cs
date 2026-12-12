using PDFWorkset.Models;

namespace PDFWorkset.Services;

public interface IImageToPdfService
{
    Task<ConversionResult> ConvertAsync(
        ImageToPdfRequest request,
        IProgress<ConversionProgress> progress,
        CancellationToken cancellationToken);
}
