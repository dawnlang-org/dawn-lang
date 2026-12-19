cuda_tile.module @m {
  entry @moe_combine_k2_bf16(%arg0: tile<ptr<bf16>>, %arg1: tile<ptr<i32>>, %arg2: tile<ptr<f32>>, %arg3: tile<ptr<bf16>>) {
    %0 = make_token : token
    %1 = constant <i32: 0> : tile<i32>
    %2 = assume div_by<16>, %arg0 : tile<ptr<bf16>>
    %3 = offset %2, %1 : tile<ptr<bf16>>, tile<i32> -> tile<ptr<bf16>>
    %4 = make_tensor_view %3, shape = [256, 257], strides = [257, 1] : tensor_view<256x257xbf16, strides=[257, 1]>
    %5 = make_partition_view %4 : partition_view<tile=(1x256), padding_value = zero, tensor_view<256x257xbf16, strides=[257, 1]>, dim_map=[0, 1]>
    %6, %7, %8 = get_tile_block_id : tile<i32>
    %9 = constant <f32: 0.0> : tile<1x256xf32>
    %10 = constant <i32: 2> : tile<i32>
    %11 = constant <i32: 1> : tile<i32>
    %12 = for %13 in (%1 to %10, step %11) : tile<i32> iter_values(%14 = %9) -> (tile<1x256xf32>) {
      %15 = assume div_by<16>, %arg1 : tile<ptr<i32>>
      %16 = make_tensor_view %15, shape = [64, 2], strides = [2, 1] : tensor_view<64x2xi32, strides=[2, 1]>
      %17 = make_partition_view %16 : partition_view<tile=(1x1), padding_value = zero, tensor_view<64x2xi32, strides=[2, 1]>, dim_map=[0, 1]>
      %18, %19, %20 = get_tile_block_id : tile<i32>
      %21, %22 = load_view_tko weak %17[%18, %13] token=%0 : partition_view<tile=(1x1), padding_value = zero, tensor_view<64x2xi32, strides=[2, 1]>, dim_map=[0, 1]>, tile<i32> -> tile<1x1xi32>, token
      %23 = reshape %21 : tile<1x1xi32> -> tile<i32>
      %24 = assume div_by<16>, %arg2 : tile<ptr<f32>>
      %25 = make_tensor_view %24, shape = [64, 2], strides = [2, 1] : tensor_view<64x2xf32, strides=[2, 1]>
      %26 = make_partition_view %25 : partition_view<tile=(1x1), padding_value = zero, tensor_view<64x2xf32, strides=[2, 1]>, dim_map=[0, 1]>
      %27, %28 = load_view_tko weak %26[%18, %13] token=%0 : partition_view<tile=(1x1), padding_value = zero, tensor_view<64x2xf32, strides=[2, 1]>, dim_map=[0, 1]>, tile<i32> -> tile<1x1xf32>, token
      %29 = reshape %27 : tile<1x1xf32> -> tile<f32>
      %30, %31 = load_view_tko weak %5[%23, %7] token=%0 : partition_view<tile=(1x256), padding_value = zero, tensor_view<256x257xbf16, strides=[257, 1]>, dim_map=[0, 1]>, tile<i32> -> tile<1x256xbf16>, token
      %32 = ftof %30 rounding<nearest_even> : tile<1x256xbf16> -> tile<1x256xf32>
      %33 = reshape %29 : tile<f32> -> tile<1x1xf32>
      %34 = broadcast %33 : tile<1x1xf32> -> tile<1x256xf32>
      %35 = fma %32, %34, %14 rounding<nearest_even> : tile<1x256xf32>
      continue %35 : tile<1x256xf32>
    }
    %36 = ftof %12 rounding<nearest_even> : tile<1x256xf32> -> tile<1x256xbf16>
    %37 = assume div_by<16>, %arg3 : tile<ptr<bf16>>
    %38 = make_tensor_view %37, shape = [64, 257], strides = [257, 1] : tensor_view<64x257xbf16, strides=[257, 1]>
    %39 = make_partition_view %38 : partition_view<tile=(1x256), padding_value = zero, tensor_view<64x257xbf16, strides=[257, 1]>, dim_map=[0, 1]>
    %40, %41, %42 = get_tile_block_id : tile<i32>
    %43, %44, %45 = get_tile_block_id : tile<i32>
    %46 = store_view_tko weak %36, %39[%40, %44] token=%0 : tile<1x256xbf16>, partition_view<tile=(1x256), padding_value = zero, tensor_view<64x257xbf16, strides=[257, 1]>, dim_map=[0, 1]>, tile<i32> -> token
    return
  }
}
