package main

import (
 "context"
 "crypto/sha256"
 "encoding/hex"
 "flag"
 "io"
 "log"
 "os/exec"
 "sync"
 "time"

 "cdn-client/pb"
 "github.com/songgao/water"
 "google.golang.org/grpc"
 "google.golang.org/grpc/credentials/insecure"
)

var (
 serverAddr = flag.String("server", "", "server host:port (required)")
 token = flag.String("token", "", "session token (required)")
 tunName = flag.String("tun", "opkgtun0", "TUN interface name")
)

func ipExec(args ...string) {
 if out, err := exec.Command("ip", args...).CombinedOutput(); err != nil {
  log.Printf("ip %v: %v (%s)", args, err, out)
 }
}

func main() {
 flag.Parse()
 if *serverAddr == "" || *token == "" {
  log.Fatal("-server and -token required")
 }
 conn, err := grpc.Dial(*serverAddr,
  grpc.WithTransportCredentials(insecure.NewCredentials()),
  grpc.WithDefaultCallOptions(grpc.MaxCallRecvMsgSize(4*1024*1024)),
 )
 if err != nil { log.Fatalf("dial: %v", err) }
 defer conn.Close()
 cli := pb.NewContentDeliveryClient(conn)

 regCtx, cancel := context.WithTimeout(context.Background(), 15*time.Second)
 reg, err := cli.Register(regCtx, &pb.RegisterRequest{SessionToken: *token})
 cancel()
 if err != nil { log.Fatalf("register: %v", err) }
 log.Printf("assigned: %s  gateway: %s/%d", reg.AssignedIp, reg.Gateway, reg.PrefixLen)

 ifce, err := water.New(water.Config{
  DeviceType: water.TUN,
  PlatformSpecificParams: water.PlatformSpecificParams{Name: *tunName},
 })
 if err != nil { log.Fatalf("create %s: %v", *tunName, err) }
 ipExec("addr", "add", reg.AssignedIp+"/24", "dev", *tunName)
 ipExec("link", "set", *tunName, "up")
 log.Printf("%s up: %s", *tunName, reg.AssignedIp)

 var wg sync.WaitGroup
 wg.Add(2)

 // Upstream: batching at 32 KiB / 20 ms; original prototype behavior.
 go func() {
  defer wg.Done()
  buf := make([]byte, 65535)
  var blob []byte
  var lens []int32
  var mu sync.Mutex
  flush := func() {
   mu.Lock()
   if len(blob) == 0 { mu.Unlock(); return }
   b, l := blob, lens
   blob, lens = nil, nil
   mu.Unlock()
   h := sha256.Sum256(b)
   _, err := cli.Send(context.Background(), &pb.PacketBatch{
    SessionToken: *token, TsUnixMs: time.Now().UnixMilli(),
    PacketBlob: b, PrefixLen: l, Checksum: hex.EncodeToString(h[:]),
   })
   if err != nil { log.Printf("send: %v", err) }
  }
  go func() {
   t := time.NewTicker(20 * time.Millisecond)
   defer t.Stop()
   for range t.C { flush() }
  }()
  for {
   n, err := ifce.Read(buf)
   if err != nil { log.Printf("tun read: %v", err); return }
   mu.Lock()
   blob = append(blob, buf[:n]...)
   lens = append(lens, int32(n))
   need := len(blob) >= 32*1024
   mu.Unlock()
   if need { flush() }
  }
 }()

 // Downstream: reconnect and checksum checking; original prototype behavior.
 go func() {
  defer wg.Done()
  var lastOffset int64
  for {
   err := func() error {
    stream, err := cli.Stream(context.Background(), &pb.StreamRequest{
     SessionToken: *token, Offset: lastOffset,
    })
    if err != nil { return err }
    for {
     chunk, err := stream.Recv()
     if err == io.EOF { return nil }
     if err != nil { return err }
     if chunk.DoReset {
      lastOffset = chunk.ServerOffset
      log.Printf("RESET -> %d", lastOffset)
      continue
     }
     for _, sub := range chunk.Payload {
      if chunk.Checksum != "" {
       h := sha256.Sum256(sub)
       if hex.EncodeToString(h[:]) != chunk.Checksum {
        log.Printf("checksum mismatch, drop chunk")
        continue
       }
      }
      if _, err := ifce.Write(sub); err != nil { return err }
      lastOffset += int64(len(sub))
     }
    }
   }()
   if err != nil {
    log.Printf("stream: %v; reconnect in 2s", err)
    time.Sleep(2 * time.Second)
   }
  }
 }()
 wg.Wait()
}
