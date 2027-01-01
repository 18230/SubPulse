package com.subpulse.mobile;

import android.content.*;
import android.graphics.*;
import android.graphics.drawable.GradientDrawable;
import android.os.*;
import android.text.TextUtils;
import android.view.*;
import android.widget.*;

final class CaptionOverlay implements SharedPreferences.OnSharedPreferenceChangeListener {
    private final WindowManager wm;
    private final WindowManager.LayoutParams lp=new WindowManager.LayoutParams();
    private final LinearLayout panel;
    private final TextView previous, original, translated, frozenBadge;
    private final SharedPreferences prefs;
    private final Handler main=new Handler(Looper.getMainLooper());
    private final Runnable hide;
    private final float density;
    private int width,height;
    private float x,y;
    private int x0,y0;
    private boolean frozen, hasPending;
    private int liveId;
    private String liveSource="", liveText="", livePrevText="";
    private boolean liveCommitted;

    CaptionOverlay(Context context,SharedPreferences preferences){
        wm=context.getSystemService(WindowManager.class);
        prefs=preferences;
        density=context.getResources().getDisplayMetrics().density;
        panel=new LinearLayout(context);
        panel.setOrientation(LinearLayout.VERTICAL);
        panel.setPadding(dp(12),dp(7),dp(12),dp(9));
        panel.setGravity(Gravity.CENTER);
        frozenBadge=new TextView(context);
        frozenBadge.setText("已定格");
        frozenBadge.setTextColor(0xff4ce0a0);
        frozenBadge.setTextSize(10f);
        frozenBadge.setGravity(Gravity.CENTER);
        frozenBadge.setPadding(0,0,0,dp(1));
        frozenBadge.setVisibility(View.GONE);
        previous=new TextView(context);
        previous.setTextColor(0xa6ffffff);
        previous.setGravity(Gravity.CENTER);
        previous.setSingleLine(true);
        previous.setMaxLines(1);
        previous.setEllipsize(TextUtils.TruncateAt.START);
        previous.setPadding(0,0,0,dp(2));
        previous.setVisibility(View.GONE);
        original=new TextView(context);translated=new TextView(context);
        original.setTextColor(0xffdbebe9);original.setGravity(Gravity.CENTER);original.setMaxLines(3);
        translated.setGravity(Gravity.CENTER);translated.setMaxLines(4);
        translated.setTypeface(Typeface.DEFAULT_BOLD);
        panel.addView(frozenBadge);panel.addView(previous);panel.addView(original);panel.addView(translated);
        panel.setVisibility(View.GONE);
        lp.type=WindowManager.LayoutParams.TYPE_APPLICATION_OVERLAY;
        lp.format=PixelFormat.TRANSLUCENT;
        lp.gravity=Gravity.TOP|Gravity.LEFT;
        lp.height=-2;
        hide=()->{
            panel.setVisibility(View.GONE);
            liveId=0; liveSource=""; liveText=""; livePrevText=""; liveCommitted=false; hasPending=false;
            previous.setText(""); previous.setVisibility(View.GONE);
        };
        panel.setOnTouchListener((view,e)->{
            switch(e.getActionMasked()){
                case MotionEvent.ACTION_DOWN:
                    x=e.getRawX();y=e.getRawY();x0=lp.x;y0=lp.y;
                    frozen=true;
                    main.removeCallbacks(hide);
                    updateBackground();
                    frozenBadge.setVisibility(View.VISIBLE);
                    return true;
                case MotionEvent.ACTION_MOVE:
                    lp.x=clamp(x0+(int)(e.getRawX()-x),width-lp.width);
                    lp.y=clamp(y0+(int)(e.getRawY()-y),height-panel.getHeight());
                    wm.updateViewLayout(panel,lp);return true;
                case MotionEvent.ACTION_UP:
                case MotionEvent.ACTION_CANCEL:
                    prefs.edit().putFloat("x",lp.x/(float)Math.max(1,width-lp.width))
                        .putFloat("y",lp.y/(float)Math.max(1,height-panel.getHeight())).apply();
                    frozen=false;
                    frozenBadge.setVisibility(View.GONE);
                    updateBackground();
                    if(hasPending){
                        hasPending=false;
                        render(livePrevText,liveSource,liveText,liveCommitted);
                    }
                    if(panel.getVisibility()==View.VISIBLE){
                        main.removeCallbacks(hide);
                        main.postDelayed(hide,liveCommitted?6500:4000);
                    }
                    return true;
                default:return true;
            }
        });
        apply();
        wm.addView(panel,lp);
        prefs.registerOnSharedPreferenceChangeListener(this);
    }
    private int dp(int n){return (int)(density*n);}
    private int clamp(int value,int max){return Math.max(0,Math.min(value,max));}
    private void updateBackground(){
        GradientDrawable bg=new GradientDrawable();
        bg.setCornerRadius(dp(13));
        bg.setColor(Color.argb(255*prefs.getInt("opacity",76)/100,9,20,25));
        if(frozen) bg.setStroke(dp(1),0xaa4ce0a0);
        panel.setBackground(bg);
    }
    void apply(){
        Point p=new Point();
        wm.getDefaultDisplay().getSize(p);
        width=p.x;height=p.y;
        lp.width=Math.min(dp(660),width-dp(24));
        boolean locked=prefs.getBoolean("locked",false);
        lp.flags=WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE|WindowManager.LayoutParams.FLAG_NOT_TOUCH_MODAL;
        if(locked)lp.flags|=WindowManager.LayoutParams.FLAG_NOT_TOUCHABLE;
        lp.alpha=locked?0.79f:1f;
        lp.x=(int)(prefs.getFloat("x",.5f)*(width-lp.width));
        lp.y=(int)(prefs.getFloat("y",.78f)*Math.max(0,height-Math.max(panel.getHeight(),dp(78))));
        int size=prefs.getInt("size",20);
        translated.setTextSize(size);
        original.setTextSize(size*.74f);
        previous.setTextSize(Math.max(11f,size*.78f));
        previous.setVisibility(previous.length()>0?View.VISIBLE:View.GONE);
        original.setVisibility(prefs.getBoolean("original",true)&&original.length()>0?View.VISIBLE:View.GONE);
        updateBackground();
        if(panel.isAttachedToWindow())wm.updateViewLayout(panel,lp);
    }
    private void render(String prev,String source,String value,boolean committed){
        boolean showPrev=!prev.isEmpty()&&!prev.equals(value);
        previous.setText(showPrev?prev:"");
        previous.setVisibility(showPrev?View.VISIBLE:View.GONE);
        original.setText(source.equals(value)?"":source);
        original.setVisibility(original.length()>0&&prefs.getBoolean("original",true)?View.VISIBLE:View.GONE);
        translated.setText(value);
        translated.setTextColor(committed?Color.WHITE:0xffb6dcd1);
        panel.setVisibility(View.VISIBLE);
    }
    void show(int id,String source,String value,boolean committed){
        if(id>0&&liveId>0&&id!=liveId&&!liveText.isEmpty()){
            livePrevText=liveText;
        }
        liveId=id;
        liveSource=source;
        liveText=value;
        liveCommitted=committed;
        if(frozen){
            hasPending=true;
            return;
        }
        main.removeCallbacks(hide);
        render(livePrevText,source,value,committed);
        main.postDelayed(hide,committed?6500:4000);
    }
    public void onSharedPreferenceChanged(SharedPreferences p,String k){apply();}
    void close(){
        prefs.unregisterOnSharedPreferenceChangeListener(this);
        main.removeCallbacksAndMessages(null);
        if(panel.isAttachedToWindow())wm.removeViewImmediate(panel);
    }
}
