namespace Kestrel;

/// <summary>One place the bird can be. The numbers move together on springs, so any pose
/// leads into any other.</summary>
public struct BirdPose(double x, double y, double width, double angle = 0, double fold = 0, double lift = 0, double tail = 0, double head = 0, double flap = 0)
{
    public double X = x, Y = y, Width = width, Angle = angle, Fold = fold, Lift = lift, Tail = tail, Head = head, Flap = flap;
    /// <summary>Moves every number a little towards the goal.</summary>
    public static void Spring(ref BirdPose now, ref BirdPose speed, in BirdPose goal, double stiff, double damp, double dt)
    {
        static void one(ref double n, ref double v, double g, double k, double d, double t) { v += ((g - n) * k - v * d) * t; n += v * t; }
        one(ref now.X, ref speed.X, goal.X, stiff, damp, dt); one(ref now.Y, ref speed.Y, goal.Y, stiff, damp, dt); one(ref now.Width, ref speed.Width, goal.Width, stiff, damp, dt);
        one(ref now.Angle, ref speed.Angle, goal.Angle, stiff, damp, dt); one(ref now.Fold, ref speed.Fold, goal.Fold, stiff, damp, dt); one(ref now.Lift, ref speed.Lift, goal.Lift, stiff, damp, dt);
        one(ref now.Tail, ref speed.Tail, goal.Tail, stiff, damp, dt); one(ref now.Head, ref speed.Head, goal.Head, stiff, damp, dt); one(ref now.Flap, ref speed.Flap, goal.Flap, stiff, damp, dt);
    }
}

/// <summary>What the bird is doing. It is how the app says what it is doing.</summary>
public enum BirdMood { Ready, Listening, Working, Done, Low }

/// <summary>Moves the bird from what it was doing to what it does now.</summary>
public sealed class BirdFlight
{
    public struct Frame { public BirdPose Pose; public double Phase, Bob, Twist; }
    static BirdPose PoseOf(BirdMood mood) => mood switch
    {
        BirdMood.Ready => new(197, 372, 610, lift: 0.1),
        BirdMood.Listening => new(197, 440, 500, -0.04, 0.12, 0.1, 0.4, 0.16, 0.66),
        BirdMood.Working => new(214, 340, 470, 2.2, 1.02, tail: -0.28),
        BirdMood.Done => new(197, 420, 570, -0.1, lift: 0.62, tail: 0.6, flap: 0.25),
        _ => new(197, 560, 400, lift: 0.1),
    };
    BirdPose now = PoseOf(BirdMood.Ready), speed; double phase, time, kick, voice;
    public double Trail { get; private set; }
    public double Run { get; private set; }
    public BirdMood Mood = BirdMood.Ready;

    /// <summary>A step was done.</summary>
    public void Step() => kick = 1;
    /// <summary>Without motion there is only the pose.</summary>
    public Frame Still() { var pose = PoseOf(Mood); pose.Flap = 0; return new() { Pose = pose }; }

    public Frame Advance(double passed, double level)
    {
        double dt = Math.Clamp(passed, 0, 0.1); bool dive = Mood == BirdMood.Working, glides = Mood is BirdMood.Ready or BirdMood.Low;
        time += dt; kick = Math.Max(0, kick - dt * 3.2);
        voice += ((Mood == BirdMood.Listening ? level : 0) - voice) * Math.Min(1, dt * 12);
        var goal = PoseOf(Mood); if (dive) goal.Fold -= kick * 0.75;
        double stiff = Mood switch { BirdMood.Listening or BirdMood.Done => 60, BirdMood.Working => 95, _ => 26 }, damp = 2 * Math.Sqrt(stiff) * (Mood == BirdMood.Done ? 0.72 : 0.9);
        // Small steps, so a slow frame can't throw the spring.
        for (int i = 0; i < 8; i++) BirdPose.Spring(ref now, ref speed, goal, stiff, damp, dt / 8);
        // Now and then a gliding kestrel beats its wings a few times.
        double spell = time % 5.2, burst = glides && spell is > 3.2 and < 4.7 ? Math.Max(0, Math.Sin((spell - 3.2) / 1.5 * Math.PI)) : 0;
        phase += dt * ((Mood is BirdMood.Listening or BirdMood.Done ? 13 : 11.5) + voice * 5);
        Trail += ((dive ? 1 : 0) - Trail) * Math.Min(1, dt * 7); Run += dt * 420;
        double breeze = dive ? 0 : 1; var frame = new Frame { Pose = now, Phase = phase };
        frame.Pose.Flap = now.Flap * (Mood == BirdMood.Listening ? 0.8 + voice * 0.8 : 1) + burst * 0.75;
        frame.Bob = -Math.Sin(phase - 0.5) * frame.Pose.Flap * 26;
        frame.Pose.Lift += breeze * Math.Sin(time * 0.9) * 0.07 + (dive ? Math.Sin(time * 34) * 0.02 : 0);
        frame.Pose.Angle += breeze * Math.Sin(time * 0.55) * 0.03;
        frame.Pose.X += breeze * Math.Sin(time * 0.43) * 5; frame.Pose.Y += breeze * Math.Sin(time * 0.7) * 5;
        if (glides) frame.Pose.Head += Math.Sin(time * 0.6) * 0.07;
        frame.Twist = breeze * Math.Sin(time * 0.8 + 1) * 0.1;
        return frame;
    }
}

public struct SkyVertex { public float X, Y, U, V, Light; }

/// <summary>One real photo of a kestrel, bent the way a wing bends. The points are read off the
/// photo, 1500 across. A wing's stations go from the shoulder to the tip, each with a place on the
/// front edge and one on the back edge.</summary>
public static class BirdRig
{
    readonly record struct P(double X, double Y)
    {
        public static P operator +(P a, P b) => new(a.X + b.X, a.Y + b.Y);
        public static P operator -(P a, P b) => new(a.X - b.X, a.Y - b.Y);
        public static P operator *(P a, double k) => new(a.X * k, a.Y * k);
        public double Dot(P o) => X * o.X + Y * o.Y;
        public double Length => Math.Sqrt(X * X + Y * Y);
        public P Turned(double angle) { double c = Math.Cos(angle), s = Math.Sin(angle); return new(X * c - Y * s, X * s + Y * c); }
    }
    const int Stations = 44, Chord = 8, Wide = 26, Tall = 40, WingCount = (Stations + 1) * (Chord + 1);
    public const int VertexCount = WingCount * 2 + (Tall + 1) * (Wide + 1);
    static readonly P neck = new(820, 128), hip = new(735, 440), middle = new(790, 250);
    // Along the body, tail to head.
    static readonly P spine = (neck - hip) * (1 / (neck - hip).Length), across = new(-((neck - hip) * (1 / (neck - hip).Length)).Y, ((neck - hip) * (1 / (neck - hip).Length)).X);
    // The photo cut out, 1638 by 720, twice: the body alone, then all of it.
    const double PhotoW = 1500, PhotoH = 1500.0 * 720 / 1638;
    static readonly (P Front, P Back)[] left = Fine([742,128,690,330, 705,104,648,316, 655,86,575,298, 604,46,500,290, 540,58,430,290, 440,106,358,302, 340,168,286,328, 240,230,214,350, 150,284,112,394, 70,316,44,430, -6,340,-2,436]);
    static readonly (P Front, P Back)[] right = Fine([868,150,820,340, 905,136,856,354, 975,138,930,358, 1075,128,1030,378, 1140,158,1080,398, 1230,226,1136,436, 1312,316,1196,466, 1384,398,1280,520, 1446,470,1356,566, 1494,528,1424,612, 1516,574,1474,620]);

    /// <summary>Wings go tip first, so nearer feathers lie over farther ones when folded.</summary>
    public static readonly ushort[] Indices = Grid();
    static ushort[] Grid()
    {
        var list = new List<ushort>();
        void grid(int start, int rows, int columns)
        {
            for (int i = 0; i < rows; i++) for (int j = 0; j < columns; j++)
            {
                int a = start + i * (columns + 1) + j, b = a + columns + 1;
                list.AddRange([(ushort)a, (ushort)(a + 1), (ushort)b, (ushort)(a + 1), (ushort)(b + 1), (ushort)b]);
            }
        }
        grid(0, Stations, Chord); grid(WingCount, Stations, Chord); grid(WingCount * 2, Tall, Wide);
        return [.. list];
    }
    static double Smooth(double a, double b, double x) { double t = Math.Clamp((x - a) / (b - a), 0, 1); return t * t * (3 - 2 * t); }
    static P Spline(P a, P b, P c, P d, double t) => (b * 2 + (c - a) * t + (a * 2 - b * 5 + c * 4 - d) * (t * t) + (b * 3 - a - c * 3 + d) * (t * t * t)) * 0.5;
    /// <summary>The stations between the ones that were read off never change.</summary>
    static (P, P)[] Fine(double[] n)
    {
        int count = n.Length / 4;
        (P F, P B) at(int i) { i = Math.Clamp(i, 0, count - 1) * 4; return (new(n[i], n[i + 1]), new(n[i + 2], n[i + 3])); }
        var all = new (P, P)[Stations + 1];
        for (int i = 0; i <= Stations; i++)
        {
            double f = (double)i / Stations * (count - 1); int k = Math.Min(count - 2, (int)f); double t = f - k;
            all[i] = (Spline(at(k - 1).F, at(k).F, at(k + 1).F, at(k + 2).F, t), Spline(at(k - 1).B, at(k).B, at(k + 1).B, at(k + 2).B, t));
        }
        return all;
    }

    public static void Write(in BirdFlight.Frame frame, double scale, SkyVertex[] into)
    {
        var q = frame.Pose; double size = q.Width / 1500, c = Math.Cos(q.Angle), s = Math.Sin(q.Angle), phase = frame.Phase; var bob = new P(0, frame.Bob);
        void put(int n, P at, P from, double light, bool whole)
        {
            var d = (at - middle) * size; double v = Math.Clamp(from.Y / PhotoH, 0.001, 0.998) * 0.5 + (whole ? 0.5 : 0);
            into[n] = new() { X = (float)((q.X + d.X * c - d.Y * s) * scale), Y = (float)((q.Y + d.X * s + d.Y * c) * scale), U = (float)(from.X / PhotoW), V = (float)v, Light = (float)light };
        }
        void wing((P Front, P Back)[] rail, double side, int start)
        {
            P at = default, before = default;
            for (int i = 0; i <= Stations; i++)
            {
                double w = Math.Clamp(((double)i / Stations - 0.09) / 0.91, 0, 1); var (front, back) = rail[i]; var center = (front + back) * 0.5;
                // The tip follows the shoulder a little late, which is what makes it a wing.
                double raised = (q.Flap * Math.Sin(phase - w * 1.15) + q.Lift) * Smooth(0, 0.75, w), arm = Smooth(0, 0.12, w) * (1 - Smooth(0.32, 0.5, w)), hand = Smooth(0.3, 0.62, w);
                double turn = side * (q.Fold * (arm * 0.62 - hand * (side > 0 ? 0.98 : 0.72)) - Math.Max(0, raised) * 0.16 * hand);
                if (i == 0) at = center;
                else
                {
                    var d = (center - before).Turned(turn);
                    // Seen from below, a raised or lowered wing gets shorter and shifts up or down.
                    double along = d.Dot(spine); var outward = d - spine * along;
                    at += outward * (Math.Cos(raised * 1.05) * (1 - q.Fold * 0.2 * arm));
                    at += spine * (along * (1 - 0.55 * Math.Max(0, Math.Sin(raised))) + outward.Length * Math.Sin(raised) * 0.8);
                }
                before = center;
                var half = (back - front) * 0.5; double k = 1 - q.Fold * 0.3 * hand + Math.Sin(raised) * 0.1 * w, light = 1 + Math.Clamp(-raised, -1, 1) * 0.24 * w - q.Fold * 0.1 * hand;
                for (int j = 0; j <= Chord; j++) { double v = (double)j / Chord * 2 - 1; put(start + (Stations - i) * (Chord + 1) + j, at + (half * (v * k)).Turned(turn * 0.8) + bob, center + half * v, light, true); }
            }
        }
        wing(left, 1, 0); wing(right, -1, WingCount);
        for (int i = 0; i <= Tall; i++) for (int j = 0; j <= Wide; j++)
        {
            var from = new P(565 + (double)j / Wide * 410, -4 + (double)i / Tall * 663); var at = from;
            double d = (from - hip).Dot(spine), side = (from - hip).Dot(across), tail = Smooth(0, 190, -d), head = Smooth(265, 345, d);
            if (tail > 0) at = hip + (at + across * (side * q.Tail * tail) - hip).Turned(frame.Twist * tail);
            if (head > 0) at = neck + (at - neck).Turned(q.Head * head);
            // The body bobs with each beat and the head doesn't. That is how a kestrel hovers.
            put(WingCount * 2 + i * (Wide + 1) + j, at + bob * (1 - head), from, 1, false);
        }
    }
}

/// <summary>Draws the bird and the dots of the logo behind it. All pictures are blue, green, red,
/// alpha with the colors already multiplied.</summary>
public sealed class BirdPainter
{
    readonly List<(int W, int H, byte[] Data)> photo = []; readonly SkyVertex[] points = new SkyVertex[BirdRig.VertexCount]; float[] room = [];
    /// <summary>More dots to a pixel than the screen has, so edges are soft.</summary>
    const int Fine = 2;

    public BirdPainter(int width, int height, byte[] picture)
    {
        photo.Add((width, height, picture));
        while (photo[^1] is { W: > 64 } p)
        {
            int w = p.W / 2, h = p.H / 2; var half = new byte[w * h * 4];
            for (int y = 0; y < h; y++) for (int x = 0; x < w; x++) for (int c = 0; c < 4; c++)
            {
                int a = (y * 2 * p.W + x * 2) * 4 + c, b = a + p.W * 4;
                half[(y * w + x) * 4 + c] = (byte)((p.Data[a] + p.Data[a + 4] + p.Data[b] + p.Data[b + 4] + 2) / 4);
            }
            photo.Add((w, h, half));
        }
    }

    /// <summary>Center and stage are in points, density is pixels to a point.</summary>
    public void Draw(BirdFlight.Frame frame, BirdFlight flight, bool still, Spot center, double stageW, double stageH, double density, byte[] into, int width, int height)
    {
        double scale = Math.Min(stageW / 590, stageH / 255); var placed = frame;
        // Anchored to its stage, with a little of the breeze.
        placed.Pose.X = center.X / scale + (frame.Pose.X - 197) * 0.08; placed.Pose.Y = center.Y / scale - 20 + (frame.Pose.Y - 400) * 0.03; placed.Bob = frame.Bob * 0.55;
        BirdRig.Write(placed, scale * density * Fine, points);
        int w = width * Fine, h = height * Fine; if (room.Length != w * h * 4) room = new float[w * h * 4]; else Array.Clear(room);
        if (!still) Dots(placed, flight, scale, density * Fine, w, h);
        // The size of the photo that has about one of its pixels to each of ours.
        double shown = frame.Pose.Width * scale * density * Fine; int level = 0; while (level < photo.Count - 1 && photo[level + 1].W >= shown) level++;
        var picture = photo[level];
        for (int i = 0; i < BirdRig.Indices.Length; i += 3) Triangle(points[BirdRig.Indices[i]], points[BirdRig.Indices[i + 1]], points[BirdRig.Indices[i + 2]], picture, w, h);
        const float share = 1f / (Fine * Fine);
        for (int y = 0; y < height; y++) for (int x = 0; x < width; x++) for (int c = 0; c < 4; c++)
        {
            float sum = 0; for (int j = 0; j < Fine; j++) { int at = ((y * Fine + j) * w + x * Fine) * 4 + c; for (int i = 0; i < Fine; i++) sum += room[at + i * 4]; }
            into[(y * width + x) * 4 + c] = (byte)Math.Min(255, sum * share + 0.5f);
        }
    }

    void Dots(in BirdFlight.Frame frame, BirdFlight flight, double scale, double density, int w, int h)
    {
        if (flight.Trail <= 0.02) return;
        double angle = frame.Pose.Angle - 1.31, ax = Math.Cos(angle), ay = Math.Sin(angle);
        for (int i = 0; i < 36; i++)
        {
            double back = 36 + i * 10 + flight.Run % 10;
            for (int j = -4; j <= 4; j++)
            {
                double x = (frame.Pose.X - ax * back - ay * j * 9) * scale, y = (frame.Pose.Y - ay * back + ax * j * 9) * scale;
                // Fades out before the top of the capsule, which would cut the dots off.
                double shown = flight.Trail * 0.78 * Math.Max(0, 1 - back / 360) * (1 - Math.Abs(j) / 6.0) * Math.Clamp((y - 3) / 12, 0, 1);
                if (shown <= 0.04) continue;
                double r = Math.Max(1.6, 6.2 * (1 - back / 520) * scale) * density / 2; x *= density; y *= density;
                for (int py = Math.Max(0, (int)(y - r)); py <= Math.Min(h - 1, (int)(y + r)); py++) for (int px = Math.Max(0, (int)(x - r)); px <= Math.Min(w - 1, (int)(x + r)); px++)
                    if ((px + 0.5 - x) * (px + 0.5 - x) + (py + 0.5 - y) * (py + 0.5 - y) <= r * r) { int at = (py * w + px) * 4; float a = (float)shown; for (int c = 0; c < 4; c++) room[at + c] = room[at + c] * (1 - a) + 255 * a; }
            }
        }
    }

    void Triangle(SkyVertex a, SkyVertex b, SkyVertex c, (int W, int H, byte[] Data) picture, int w, int h)
    {
        float area = (b.X - a.X) * (c.Y - a.Y) - (b.Y - a.Y) * (c.X - a.X);
        if (area == 0 || !float.IsFinite(area)) return;
        if (area < 0) { (b, c) = (c, b); area = -area; }
        int x0 = Math.Max(0, (int)MathF.Floor(Math.Min(a.X, Math.Min(b.X, c.X)))), x1 = Math.Min(w - 1, (int)MathF.Ceiling(Math.Max(a.X, Math.Max(b.X, c.X))));
        int y0 = Math.Max(0, (int)MathF.Floor(Math.Min(a.Y, Math.Min(b.Y, c.Y)))), y1 = Math.Min(h - 1, (int)MathF.Ceiling(Math.Max(a.Y, Math.Max(b.Y, c.Y))));
        // A pixel on an edge two triangles share belongs to only one of them.
        static bool keeps(in SkyVertex p, in SkyVertex q) => q.Y < p.Y || q.Y == p.Y && q.X > p.X;
        bool ka = keeps(b, c), kb = keeps(c, a), kc = keeps(a, b);
        for (int y = y0; y <= y1; y++) for (int x = x0; x <= x1; x++)
        {
            float px = x + 0.5f, py = y + 0.5f;
            float wa = (c.X - b.X) * (py - b.Y) - (c.Y - b.Y) * (px - b.X), wb = (a.X - c.X) * (py - c.Y) - (a.Y - c.Y) * (px - c.X), wc = (b.X - a.X) * (py - a.Y) - (b.Y - a.Y) * (px - a.X);
            if (!(wa > 0 || wa == 0 && ka) || !(wb > 0 || wb == 0 && kb) || !(wc > 0 || wc == 0 && kc)) continue;
            wa /= area; wb /= area; wc /= area;
            Sample(picture, a.U * wa + b.U * wb + c.U * wc, a.V * wa + b.V * wb + c.V * wc, a.Light * wa + b.Light * wb + c.Light * wc, (y * w + x) * 4);
        }
    }
    void Sample((int W, int H, byte[] Data) p, float u, float v, float light, int at)
    {
        float x = Math.Clamp(u * p.W - 0.5f, 0, p.W - 1.001f), y = Math.Clamp(v * p.H - 0.5f, 0, p.H - 1.001f); int ix = (int)x, iy = (int)y; x -= ix; y -= iy;
        int i = (iy * p.W + ix) * 4, j = i + p.W * 4; var d = p.Data;
        float mix(int c) => (d[i + c] * (1 - x) + d[i + 4 + c] * x) * (1 - y) + (d[j + c] * (1 - x) + d[j + 4 + c] * x) * y;
        float alpha = mix(3); if (alpha <= 0) return; float rest = 1 - alpha / 255;
        for (int c = 0; c < 3; c++) room[at + c] = room[at + c] * rest + Math.Min(alpha, mix(c) * light);
        room[at + 3] = room[at + 3] * rest + alpha;
    }
}
