package radiance.mixin;

import net.minecraft.client.util.Window;
import org.spongepowered.asm.mixin.Mixin;
import org.spongepowered.asm.mixin.injection.At;
import org.spongepowered.asm.mixin.injection.Inject;
import org.spongepowered.asm.mixin.injection.callback.CallbackInfo;
import radiance.Harness;

@Mixin(Window.class)
abstract class WindowMixin {
    @Inject(method = "swapBuffers", at = @At("HEAD"))
    private void radiance$frameEnd(CallbackInfo info) {
        Harness.frameEnd();
    }
}
