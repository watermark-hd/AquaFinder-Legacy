// AFFormatters.h
// サイズと日付の表示形式（Snow Leopard の Finder と同じ形にそろえる）

#import "AFCompat.h"

// 例: "12 KB", "1.2 MB", "3.45 GB"（10.6 と同じく 1000 単位）
NSString *AFFormatByteCount(unsigned long long bytes);

// 例: "2026/12/16 9:41"
NSString *AFFormatDate(NSDate *date);
