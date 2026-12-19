cuda_tile.module @m {
  entry @w4a16_splitk_reduce_s4_bf16(%arg0: tile<ptr<f32>>, %arg1: tile<ptr<bf16>>) {
    %0 = make_token : token
    %1 = constant <f32: 0.0> : tile<16x64xf32>
    %2 = constant <i32: 0> : tile<i32>
    %3 = constant <i32: 4> : tile<i32>
    %4 = constant <i32: 1> : tile<i32>
    %5 = for %6 in (%2 to %3, step %4) : tile<i32> iter_values(%7 = %1) -> (tile<16x64xf32>) {
      %8 = assume div_by<16>, %arg0 : tile<ptr<f32>>
      %9 = make_tensor_view %8, shape = [4, 1, 256], strides = [256, 256, 1] : tensor_view<4x1x256xf32, strides=[256, 256, 1]>
      %10 = make_partition_view %9 : partition_view<tile=(1x16x64), padding_value = zero, tensor_view<4x1x256xf32, strides=[256, 256, 1]>, dim_map=[0, 1, 2]>
      %11, %12, %13 = get_tile_block_id : tile<i32>
      %14, %15, %16 = get_tile_block_id : tile<i32>
      %17, %18 = load_view_tko weak %10[%6, %11, %15] token=%0 : partition_view<tile=(1x16x64), padding_value = zero, tensor_view<4x1x256xf32, strides=[256, 256, 1]>, dim_map=[0, 1, 2]>, tile<i32> -> tile<1x16x64xf32>, token
      %19 = reshape %17 : tile<1x16x64xf32> -> tile<16x64xf32>
      %20 = addf %7, %19 rounding<nearest_even> : tile<16x64xf32>
      continue %20 : tile<16x64xf32>
    }
    %21 = ftof %5 rounding<nearest_even> : tile<16x64xf32> -> tile<16x64xbf16>
    %22 = assume div_by<16>, %arg1 : tile<ptr<bf16>>
    %23 = make_tensor_view %22, shape = [1, 256], strides = [256, 1] : tensor_view<1x256xbf16, strides=[256, 1]>
    %24 = make_partition_view %23 : partition_view<tile=(16x64), padding_value = zero, tensor_view<1x256xbf16, strides=[256, 1]>, dim_map=[0, 1]>
    %25, %26, %27 = get_tile_block_id : tile<i32>
    %28, %29, %30 = get_tile_block_id : tile<i32>
    %31 = store_view_tko weak %21, %24[%25, %29] token=%0 : tile<16x64xbf16>, partition_view<tile=(16x64), padding_value = zero, tensor_view<1x256xbf16, strides=[256, 1]>, dim_map=[0, 1]>, tile<i32> -> token
    return
  }
}
