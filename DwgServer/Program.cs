// DWG → DXF 轉換伺服器(試做版),給 DSSurveyor 匯入 DWG 用。
// 使用 ACadSharp(MIT 授權)讀 DWG、寫 ASCII DXF;App 收到 DXF 後走原本的 DXF 匯入流程。
//
// 伺服器:  dotnet run                          (預設 http://0.0.0.0:5080)
// 命令列:  dotnet run -- convert in.dwg out.dxf
//          dotnet run -- dxf2dwg in.dxf out.dwg   (完整的 DXF 轉成 DWG)
//          dotnet run -- sample out.dwg [AC1018]  (產生測試用 DWG:臺中附近 TM2 座標、中文文字、圖塊屬性)
//
// 環境變數:DWG_SERVER_API_KEY 有設定時,請求必須帶相同的 X-Api-Key 標頭。
using ACadSharp;
using ACadSharp.Blocks;
using ACadSharp.Entities;
using ACadSharp.IO;
using ACadSharp.Tables;

const long MaxUploadBytes = 200L * 1024 * 1024;

if (args.Length == 3 && args[0] is "convert" or "dxf2dwg")
{
    var input = File.ReadAllBytes(args[1]);
    var warnings = new List<string>();
    byte[] output = args[0] == "convert" ? Converter.DwgToDxf(input, warnings) : Converter.DxfToDwg(input, warnings);
    File.WriteAllBytes(args[2], output);
    Console.WriteLine($"{args[1]} → {args[2]}  {input.Length:N0} → {output.Length:N0} bytes,警告 {warnings.Count} 則");
    foreach (var g in warnings.GroupBy(w => System.Text.RegularExpressions.Regex.Replace(w, @"\d+|handle:\s*\S+|name:\s*[^|]*", "#")).OrderByDescending(g => g.Count()).Take(15)) Console.WriteLine($"  {g.Count(),5} × {g.First()}");
    return;
}

if (args.Length >= 2 && args[0] == "sample")
{
    var version = args.Length > 2 ? Enum.Parse<ACadVersion>(args[2]) : ACadVersion.AC1032;
    File.WriteAllBytes(args[1], Sample.Make(version));
    Console.WriteLine($"已產生 {args[1]}({version})");
    return;
}

var builder = WebApplication.CreateBuilder(args);
builder.WebHost.ConfigureKestrel(o => o.Limits.MaxRequestBodySize = MaxUploadBytes);
if (string.IsNullOrEmpty(Environment.GetEnvironmentVariable("ASPNETCORE_URLS")))
    builder.WebHost.UseUrls("http://0.0.0.0:5080");
var app = builder.Build();
var apiKey = Environment.GetEnvironmentVariable("DWG_SERVER_API_KEY");

app.MapGet("/health", () => Results.Ok(new
{
    status = "ok",
    acadSharp = typeof(CadDocument).Assembly.GetName().Version?.ToString(),
}));

// 請求本文是 DWG 原始位元組(application/octet-stream),回應是 ASCII DXF。
app.MapPost("/convert", async (HttpRequest req, ILogger<Program> log) =>
{
    if (!string.IsNullOrEmpty(apiKey) && req.Headers["X-Api-Key"] != apiKey)
        return Results.Problem("API key 不正確", statusCode: StatusCodes.Status401Unauthorized);

    using var body = new MemoryStream();
    await req.Body.CopyToAsync(body);
    var bytes = body.ToArray();
    if (bytes.Length < 6 || bytes[0] != 'A' || bytes[1] != 'C')
        return Results.Problem("不是 DWG 檔案", statusCode: StatusCodes.Status415UnsupportedMediaType);

    var version = System.Text.Encoding.ASCII.GetString(bytes, 0, 6);
    var started = DateTime.UtcNow;
    try
    {
        var warnings = new List<string>();
        var dxf = Converter.DwgToDxf(bytes, warnings);
        var ms = (DateTime.UtcNow - started).TotalMilliseconds;
        log.LogInformation("轉換 {Version} {In:N0} → {Out:N0} bytes,{Ms:N0} ms,警告 {Warn}", version, bytes.Length, dxf.Length, ms, warnings.Count);
        req.HttpContext.Response.Headers["X-Dwg-Version"] = version;
        req.HttpContext.Response.Headers["X-Warnings"] = warnings.Count.ToString();
        return Results.File(dxf, "image/vnd.dxf", "converted.dxf");
    }
    catch (Exception e)
    {
        log.LogWarning(e, "轉換失敗 {Version} {In:N0} bytes", version, bytes.Length);
        return Results.Problem($"無法讀取這個 DWG({version}):{e.Message}", statusCode: StatusCodes.Status422UnprocessableEntity);
    }
});

app.Run();

static class Converter
{
    public static byte[] DwgToDxf(byte[] dwg, List<string> warnings)
    {
        using var input = new MemoryStream(dwg);
        // Failsafe:遇到讀不懂的物件略過並記警告,不讓整份圖檔失敗。
        var config = new DwgReaderConfiguration { Failsafe = true, ReadSummaryInfo = false };
        CadDocument doc = DwgReader.Read(input, config, (_, e) => Collect(warnings, e));
        using var output = new MemoryStream();
        DxfWriter.Write(output, doc, false, new DxfWriterConfiguration { CloseStream = false }, (_, e) => Collect(warnings, e));
        return output.ToArray();
    }

    public static byte[] DxfToDwg(byte[] dxf, List<string> warnings)
    {
        using var input = new MemoryStream(dxf);
        CadDocument doc = DxfReader.Read(input, (_, e) => Collect(warnings, e));
        using var output = new MemoryStream();
        DwgWriter.Write(output, doc, new DwgWriterConfiguration { CloseStream = false }, (_, e) => Collect(warnings, e));
        return output.ToArray();
    }

    static void Collect(List<string> warnings, NotificationEventArgs e)
    {
        if (e.NotificationType is NotificationType.Warning or NotificationType.Error)
            warnings.Add($"{e.NotificationType}: {e.Message}");
    }
}

/// 測試用 DWG:宗地(封閉聚合線 + 地號文字)、帶圓弧的道路中心線、樹木(圓)、控制點(圖塊 + 屬性)。
static class Sample
{
    const double X0 = 217000, Y0 = 2670000;

    public static byte[] Make(ACadVersion version)
    {
        var doc = new CadDocument();
        doc.Header.Version = version;
        doc.Header.CodePage = "ANSI_950";  // 臺灣 R2004 以前的圖檔用 Big5
        Layer L(string name, short aci)
        {
            var layer = new Layer(name) { Color = new Color(aci) };
            doc.Layers.Add(layer);
            return layer;
        }
        var road = L("道路中心線", 1); var parcel = L("地籍", 3); var note = L("註記", 2);
        var tree = L("樹木", 94); var cp = L("控制點", 5);

        var center = new LwPolyline(new CSMath.IVector[] { new CSMath.XY(X0, Y0 + 40), new CSMath.XY(X0 + 120, Y0 + 40),
                                                           new CSMath.XY(X0 + 180, Y0 + 100), new CSMath.XY(X0 + 180, Y0 + 200) })
        { Layer = road };
        center.Vertices[1].Bulge = 0.25;
        doc.Entities.Add(center);

        for (int i = 0; i < 3; i++)
            for (int j = 0; j < 2; j++)
            {
                double x = X0 + 10 + i * 45, y = Y0 + 50 + j * 40;
                doc.Entities.Add(new LwPolyline(new CSMath.IVector[] { new CSMath.XY(x, y), new CSMath.XY(x + 40, y),
                                                                       new CSMath.XY(x + 40, y + 35), new CSMath.XY(x, y + 35) })
                { IsClosed = true, Layer = parcel });
                doc.Entities.Add(new TextEntity($"{120 + i * 2 + j}-{i + 1}地號")
                { InsertPoint = new CSMath.XYZ(x + 12, y + 16, 0), Height = 3, Layer = note });
            }

        for (int k = 0; k < 8; k++)
            doc.Entities.Add(new Circle(new CSMath.XYZ(X0 + 5 + k * 20, Y0 + 30, 0), 1.5) { Layer = tree });

        var block = new BlockRecord("CP");
        block.Entities.Add(new Circle(new CSMath.XYZ(0, 0, 0), 0.8));
        block.Entities.Add(new Line(new CSMath.XYZ(-1.2, 0, 0), new CSMath.XYZ(1.2, 0, 0)));
        block.Entities.Add(new Line(new CSMath.XYZ(0, -1.2, 0), new CSMath.XYZ(0, 1.2, 0)));
        var def = new AttributeDefinition { Tag = "NAME", Prompt = "點名", InsertPoint = new CSMath.XYZ(1, 1, 0), Height = 2.5 };
        block.Entities.Add(def);
        doc.BlockRecords.Add(block);
        foreach (var (name, x, y) in new[] { ("K1", 0.0, 0.0), ("K2", 200.0, 10.0), ("K3", 190.0, 210.0) })
        {
            var ins = new Insert(block) { InsertPoint = new CSMath.XYZ(X0 + x, Y0 + y, 35.2), Layer = cp };
            doc.Entities.Add(ins);
            var attr = ins.Attributes.FirstOrDefault();
            if (attr != null) { attr.Value = name; attr.InsertPoint = new CSMath.XYZ(X0 + x + 1, Y0 + y + 1, 0); }
        }

        using var output = new MemoryStream();
        DwgWriter.Write(output, doc, new DwgWriterConfiguration { CloseStream = false }, null);
        return output.ToArray();
    }
}
