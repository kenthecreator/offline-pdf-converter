using Avalonia;

namespace OfflinePDFConverter.Views;

// All positions are in page points. Clamp one shared delta so a move never
// changes the arrangement, even for lines with negative width or height.
internal sealed class PageObjectSelection
{
    private readonly HashSet<object> items = new(ReferenceEqualityComparer.Instance);
    private readonly List<(object Item, Point Position)> origins = new();
    private Rect extent;
    public int Count => items.Count;
    public bool Contains(object item) => items.Contains(item);
    public object? Single => items.Count == 1 ? items.First() : null;
    public void Clear() { items.Clear(); origins.Clear(); }

    public void Toggle(object item, object? previous)
    {
        if (items.Count == 0 && previous != null) items.Add(previous);
        if (!items.Add(item)) items.Remove(item);
    }

    public void Begin()
    {
        origins.Clear();
        foreach (var item in items)
        {
            var (x, y, w, h, degrees) = item switch {
                PdfTextEditDraft t => (t.X, t.Y, t.Width, t.Height, t.RotationDegrees),
                PdfShapeEditDraft s => (s.X, s.Y, s.Width, s.Height, s.RotationDegrees),
                _ => throw new InvalidOperationException()
            };
            var angle = degrees * Math.PI / 180;
            var c = Math.Abs(Math.Cos(angle));
            var s1 = Math.Abs(Math.Sin(angle));
            var width = Math.Abs(w)*c + Math.Abs(h)*s1;
            var height = Math.Abs(w)*s1 + Math.Abs(h)*c;
            var box = new Rect(x+(w-width)/2, y+(h-height)/2, width, height);
            extent = origins.Count == 0 ? box : extent.Union(box);
            origins.Add((item, new Point(x,y)));
        }
    }

    public void Move(double dx, double dy, double width, double height)
    {
        dx = Math.Clamp(dx, Math.Min(0,-extent.Left), Math.Max(0,width-extent.Right));
        dy = Math.Clamp(dy, Math.Min(0,-extent.Top), Math.Max(0,height-extent.Bottom));
        foreach (var (item, p) in origins)
        {
            if (item is PdfTextEditDraft t) { t.X = p.X + dx; t.Y = p.Y + dy; }
            if (item is PdfShapeEditDraft s) { s.X = p.X + dx; s.Y = p.Y + dy; }
        }
    }
}
