package com.subpulse.mobile;

import java.io.File;
import java.util.concurrent.*;
import javax.imageio.ImageIO;
import com.google.zxing.BinaryBitmap;
import com.google.zxing.RGBLuminanceSource;
import com.google.zxing.common.HybridBinarizer;
import com.google.zxing.qrcode.QRCodeReader;
import okhttp3.*;

// Decode the desktop's actual QR and use the same TLS client as the Android app.
public class PairingSmoke {
    public static void main(String[] args) throws Exception {
        var img=ImageIO.read(new File(args[0]));
        int w=img.getWidth(),h=img.getHeight();
        var luma=new RGBLuminanceSource(w,h,img.getRGB(0,0,w,h,null,0,w));
        var code=new QRCodeReader().decode(new BinaryBitmap(new HybridBinarizer(luma))).getText();
        Pairing pair=new Pairing(code);
        test(pair,true);
        test(new Pairing(code.replace(pair.pin,"0".repeat(64))),false);
        System.out.println("PASS: QR, Android pairing, certificate pin mismatch rejected");
    }
    static void test(Pairing pair,boolean expected) throws Exception {
        OkHttpClient client=pair.client();
        var outcome=new CompletableFuture<Boolean>();
        WebSocket socket=pair.connect(client,"check",new WebSocketListener(){
            public void onOpen(WebSocket ws,Response r){ws.send(pair.token);}
            public void onMessage(WebSocket ws,String text){outcome.complete(text.equals("{\"type\":\"ok\"}"));}
            public void onFailure(WebSocket ws,Throwable e,Response r){
                if(e instanceof javax.net.ssl.SSLException)outcome.complete(false);
                else outcome.completeExceptionally(e);
            }
        });
        try {
            if(outcome.get(10,TimeUnit.SECONDS)!=expected)throw new AssertionError("unexpected pairing result");
        } finally {
            socket.cancel();
            client.connectionPool().evictAll();
            client.dispatcher().executorService().shutdown();
        }
    }
}
