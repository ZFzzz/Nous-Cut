#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>
#import <CoreText/CoreText.h>
#import <ImageIO/ImageIO.h>

static NSArray<NSAttributedString *> *captionLines(NSString *text, NSDictionary *style, CGFloat maxWidth) {
    NSMutableArray<NSAttributedString *> *lines = [NSMutableArray array];
    NSMutableString *line = [NSMutableString string];
    NSCharacterSet *newlines = [NSCharacterSet newlineCharacterSet];
    [text enumerateSubstringsInRange:NSMakeRange(0, text.length) options:NSStringEnumerationByComposedCharacterSequences
        usingBlock:^(NSString *part, NSRange range, NSRange enclosing, BOOL *stop) {
            BOOL newline = [part rangeOfCharacterFromSet:newlines].location != NSNotFound;
            NSAttributedString *candidate = [[NSAttributedString alloc] initWithString:[line stringByAppendingString:part] attributes:style];
            CTLineRef measured = CTLineCreateWithAttributedString((__bridge CFAttributedStringRef)candidate);
            CGFloat width = CTLineGetTypographicBounds(measured, NULL, NULL, NULL);
            CFRelease(measured);
            if (newline || (line.length && width > maxWidth)) {
                [lines addObject:[[NSAttributedString alloc] initWithString:line attributes:style]];
                [line setString:@""];
            }
            if (!newline) [line appendString:part];
        }];
    if (line.length) [lines addObject:[[NSAttributedString alloc] initWithString:line attributes:style]];
    return lines;
}

static BOOL drawCaption(NSString *text, NSURL *output, size_t width, size_t height, CGFloat fontSize, NSDictionary *style) {
    CGColorSpaceRef rgb = CGColorSpaceCreateDeviceRGB();
    CGContextRef context = CGBitmapContextCreate(NULL, width, height, 8, 0, rgb, kCGImageAlphaPremultipliedLast);
    CGColorSpaceRelease(rgb);
    if (!context) return NO;
    CGContextClearRect(context, CGRectMake(0, 0, width, height));
    NSArray<NSAttributedString *> *lines = captionLines(text, style, width * 0.83);
    [lines enumerateObjectsUsingBlock:^(NSAttributedString *value, NSUInteger index, BOOL *stop) {
        CTLineRef line = CTLineCreateWithAttributedString((__bridge CFAttributedStringRef)value);
        CGFloat ascent = 0, descent = 0;
        CGFloat measured = CTLineGetTypographicBounds(line, &ascent, &descent, NULL);
        CGFloat x = (width - measured) / 2;
        CGFloat center = height * 0.12 + (lines.count - 1 - index) * fontSize * 1.25;
        CGContextSetRGBFillColor(context, 0, 0, 0, 0.67);
        CGContextFillRect(context, CGRectMake(x - fontSize * 0.3, center - fontSize * 0.61,
                                             measured + fontSize * 0.6, fontSize * 1.23));
        CGContextSetTextPosition(context, x, center - (ascent - descent) / 2);
        CTLineDraw(line, context);
        CFRelease(line);
    }];
    CGImageRef image = CGBitmapContextCreateImage(context);
    CGContextRelease(context);
    if (!image) return NO;
    CGImageDestinationRef png = CGImageDestinationCreateWithURL((__bridge CFURLRef)output, CFSTR("public.png"), 1, NULL);
    BOOL saved = NO;
    if (png) {
        CGImageDestinationAddImage(png, image, NULL);
        saved = CGImageDestinationFinalize(png);
        CFRelease(png);
    }
    CGImageRelease(image);
    return saved;
}

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        if (argc != 3) return 1;
        NSData *data = [NSData dataWithContentsOfFile:@(argv[1])];
        if (!data) return 1;
        NSDictionary *manifest = [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL];
        NSURL *folder = [NSURL fileURLWithPath:@(argv[2]) isDirectory:YES];
        size_t width = [manifest[@"width"] unsignedIntegerValue];
        size_t height = [manifest[@"height"] unsignedIntegerValue];
        CGFloat fontSize = MAX(12, round(MIN(width, height) * 0.047));
        CTFontRef font = CTFontCreateUIFontForLanguage(kCTFontUIFontEmphasizedSystem, fontSize, NULL);
        if (!font) return 1;
        CGColorRef white = CGColorCreateGenericGray(1, 1);
        NSDictionary *style = @{(__bridge NSString *)kCTFontAttributeName:CFBridgingRelease(font),
                                 (__bridge NSString *)kCTForegroundColorAttributeName:CFBridgingRelease(white)};
        NSArray<NSString *> *captions = manifest[@"captions"];
        for (NSUInteger i = 0; i < captions.count; i++) {
            if (!captions[i].length) continue;
            NSURL *output = [folder URLByAppendingPathComponent:[NSString stringWithFormat:@"caption-%lu.png", (unsigned long)i]];
            if (!drawCaption(captions[i], output, width, height, fontSize, style)) return 1;
        }
    }
    return 0;
}
