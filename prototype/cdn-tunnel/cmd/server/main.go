package main

import (
 "context"
 "crypto/sha256"
 "encoding/hex"
 "flag"
 "io"
 "log"
 "net"
 "net/netip"
 "os/exec"
 "sync"
 "sync/atomic"
 "time"

 "cdn-tunnel/pb"
 "github.com/songgao/water"
 "google.golang.org/grpc"
 "google.golang.org/grpc/codes"
 "google.golang.org/grpc/status"
)

var (
 listenAddr = flag.String("listen", ":50051", "gRPC listen address")
 poolCIDR = flag.String("pool", "10.0.1.0/24", "client IP pool")
 tunName = flag.String("tun", "tun-srv", "server TUN name")
)

type BufferedPacket struct {
 StartOffset int64
 Data []byte
}
type SessionBuffer struct {
 mu sync.RWMutex
 packets []BufferedPacket
 byteBudget int
 totalBytes int
 globalSent int64
 notify chan struct{}
 assignedIP string
}
func NewSessionBuffer(budget int, ip string) *SessionBuffer {
 return &SessionBuffer{byteBudget: budget, notify: make(chan struct{}, 1), assignedIP: ip}
}
func (sb *SessionBuffer) Push(data []byte) {
 sb.mu.Lock()
 start := sb.globalSent
 sb.globalSent += int64(len(data))
 sb.packets = append(sb.packets, BufferedPacket{start, data})
 sb.totalBytes += len(data)
 for sb.totalBytes > sb.byteBudget && len(sb.packets) > 0 {
  sb.totalBytes -= len(sb.packets[0].Data)
  sb.packets = sb.packets[1:]
 }
 sb.mu.Unlock()
 select { case sb.notify <- struct{}{}: default: }
}
func (sb *SessionBuffer) Resume(reqOffset int64) (bool, [][]byte, int64) {
 sb.mu.RLock()
 defer sb.mu.RUnlock()
 if len(sb.packets) == 0 {
  return reqOffset < sb.globalSent, nil, sb.globalSent
 }
 if reqOffset < sb.packets[0].StartOffset { return true, nil, sb.globalSent }
 if reqOffset >= sb.globalSent { return false, nil, sb.globalSent }
 var out [][]byte
 for _, p := range sb.packets {
  end := p.StartOffset + int64(len(p.Data))
  if end <= reqOffset { continue }
  if p.StartOffset >= reqOffset {
   out = append(out, p.Data)
  } else {
   out = append(out, p.Data[reqOffset-p.StartOffset:])
  }
 }
 return false, out, sb.globalSent
}

type SessionManager struct {
 mu sync.RWMutex
 byToken map[string]*SessionBuffer
 byIP sync.Map
 nextIP uint32
 base netip.Addr
}
func NewSessionManager(cidr string) *SessionManager {
 p, err := netip.ParsePrefix(cidr)
 if err != nil { log.Fatalf("bad pool: %v", err) }
 return &SessionManager{byToken: make(map[string]*SessionBuffer), base: p.Masked().Addr()}
}
func (sm *SessionManager) GetOrAssign(token string) *SessionBuffer {
 sm.mu.Lock()
 defer sm.mu.Unlock()
 if sb, ok := sm.byToken[token]; ok { return sb }
 n := atomic.AddUint32(&sm.nextIP, 1)
 octet := (n % 250) + 2
 a4 := sm.base.As4()
 ip := netip.AddrFrom4([4]byte{a4[0], a4[1], a4[2], byte(octet)}).String()
 sb := NewSessionBuffer(16*1024*1024, ip)
 sm.byToken[token] = sb
 sm.byIP.Store(ip, sb)
 log.Printf("session %.8s… -> %s", token, ip)
 return sb
}
func (sm *SessionManager) ByIP(ip string) *SessionBuffer {
 if v, ok := sm.byIP.Load(ip); ok { return v.(*SessionBuffer) }
 return nil
}

type server struct {
 pb.UnimplementedContentDeliveryServer
 sm *SessionManager
 tun io.ReadWriter
 tunW sync.Mutex
}
func (s *server) Register(ctx context.Context, req *pb.RegisterRequest) (*pb.RegisterResponse, error) {
 if req.SessionToken == "" { return nil, status.Error(codes.InvalidArgument, "session_token required") }
 sb := s.sm.GetOrAssign(req.SessionToken)
 return &pb.RegisterResponse{AssignedIp: sb.assignedIP, Gateway: "10.0.1.1", PrefixLen: 24}, nil
}
func (s *server) Stream(req *pb.StreamRequest, stream pb.ContentDelivery_StreamServer) error {
 ctx := stream.Context()
 sb := s.sm.GetOrAssign(req.SessionToken)
 lastSent := req.Offset
 hb := time.NewTicker(30 * time.Second)
 defer hb.Stop()
 for {
  reset, fresh, serverOffset := sb.Resume(lastSent)
  if reset {
   if err := stream.Send(&pb.ContentChunk{SessionId: req.SessionToken, DoReset: true, ServerOffset: serverOffset}); err != nil { return err }
   lastSent = serverOffset
   continue
  }
  if len(fresh) > 0 {
   for _, d := range fresh {
    lastSent += int64(len(d))
    h := sha256.Sum256(d)
    if err := stream.Send(&pb.ContentChunk{
     SessionId: req.SessionToken, Seq: time.Now().UnixNano(), TsUnixMs: time.Now().UnixMilli(),
     Metrics: []int32{20, 443}, Payload: [][]byte{d}, Checksum: hex.EncodeToString(h[:]), ServerOffset: lastSent,
    }); err != nil { return err }
   }
   continue
  }
  select {
  case <-ctx.Done(): return ctx.Err()
  case <-sb.notify:
  case <-hb.C:
   if err := stream.Send(&pb.ContentChunk{SessionId: req.SessionToken, ServerOffset: lastSent}); err != nil { return err }
  }
 }
}
func (s *server) Send(ctx context.Context, b *pb.PacketBatch) (*pb.SendResponse, error) {
 h := sha256.Sum256(b.PacketBlob)
 if hex.EncodeToString(h[:]) != b.Checksum { return &pb.SendResponse{Ok: false}, nil }
 off := 0
 s.tunW.Lock()
 defer s.tunW.Unlock()
 for _, l := range b.PrefixLen {
  end := off + int(l)
  if end > len(b.PacketBlob) { break }
  if _, err := s.tun.Write(b.PacketBlob[off:end]); err != nil { log.Printf("tun write: %v", err) }
  off = end
 }
 return &pb.SendResponse{Ok: true}, nil
}
func (s *server) readTun() {
 buf := make([]byte, 65535)
 for {
  n, err := s.tun.Read(buf)
  if err != nil { log.Printf("tun read: %v", err); return }
  if n < 20 { continue }
  dst := net.IP(buf[16:20]).String()
  sb := s.sm.ByIP(dst)
  if sb == nil { continue }
  pkt := make([]byte, n)
  copy(pkt, buf[:n])
  sb.Push(pkt)
 }
}
func main() {
 flag.Parse()
 ifce, err := water.New(water.Config{
  DeviceType: water.TUN,
  PlatformSpecificParams: water.PlatformSpecificParams{Name: *tunName},
 })
 if err != nil { log.Fatalf("create %s: %v", *tunName, err) }
 for _, args := range [][]string{
  {"addr", "add", "10.0.1.1/24", "dev", *tunName},
  {"link", "set", *tunName, "up"},
 } {
  if out, err := exec.Command("ip", args...).CombinedOutput(); err != nil {
   log.Fatalf("ip %v: %v (%s)", args, err, out)
  }
 }
 s := &server{sm: NewSessionManager(*poolCIDR), tun: ifce}
 go s.readTun()
 lis, err := net.Listen("tcp", *listenAddr)
 if err != nil { log.Fatal(err) }
 gs := grpc.NewServer()
 pb.RegisterContentDeliveryServer(gs, s)
 log.Printf("listening %s, %s = 10.0.1.1/24", *listenAddr, *tunName)
 log.Fatal(gs.Serve(lis))
}
