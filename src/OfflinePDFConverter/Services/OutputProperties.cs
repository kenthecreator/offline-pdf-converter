using PdfSharp.Pdf;

namespace OfflinePDFConverter.Services;

internal sealed record OutputProperties(string Title = "", string Author = "", string Subject = "", string Keywords = "", bool MatchFilename = true)
{
    // Each async conversion, including batch retries and worker tasks, inherits its own snapshot.
    public static readonly AsyncLocal<OutputProperties?> Current = new();

    public static string Save(string destination, PdfDocument document, CancellationToken token)
    {
        var fields = Current.Value ?? new OutputProperties();
        var target = FileNameHelper.GetUniquePath(destination);
        if (fields.MatchFilename)
            document.Info.Title = Path.GetFileNameWithoutExtension(target);
        else if (fields.Title.Length > 0) document.Info.Title = fields.Title;
        if (fields.Author.Length > 0) document.Info.Author = fields.Author;
        if (fields.Subject.Length > 0) document.Info.Subject = fields.Subject;
        if (fields.Keywords.Length > 0) document.Info.Keywords = fields.Keywords;
        return AtomicFile.Write(target, path => document.Save(path), token, requireExactName: fields.MatchFilename);
    }
}
