cuda_tile.module @m {
  entry @moe_combine_k8_f32(%arg0: tile<ptr<f32>>, %arg1: tile<ptr<i32>>, %arg2: tile<ptr<f32>>, %arg3: tile<ptr<f32>>) {
    %0 = make_token : token
    %1 = constant <i32: 0> : tile<i32>
    %2 = assume div_by<16>, %arg0 : tile<ptr<f32>>
    %3 = offset %2, %1 : tile<ptr<f32>>, tile<i32> -> tile<ptr<f32>>
    %4 = make_tensor_view %3, shape = [512, 512], strides = [512, 1] : tensor_view<512x512xf32, strides=[512, 1]>
    %5 = make_partition_view %4 : partition_view<tile=(1x256), padding_value = zero, tensor_view<512x512xf32, strides=[512, 1]>, dim_map=[0, 1]>
    %6, %7, %8 = get_tile_block_id : tile<i32>
    %9 = constant <f32: 0.0> : tile<1x256xf32>
    %10 = constant <i32: 8> : tile<i32>
    %11 = constant <i32: 1> : tile<i32>
    %12 = for %13 in (%1 to %10, step %11) : tile<i32> iter_values(%14 = %9) -> (tile<1x256xf32>) {
      %15 = assume div_by<16>, %arg1 : tile<ptr<i32>>
      %16 = make_tensor_view %15, shape = [32, 8], strides = [8, 1] : tensor_view<32x8xi32, strides=[8, 1]>
      %17 = make_partition_view %16 : partition_view<tile=(1x1), padding_value = zero, tensor_view<32x8xi32, strides=[8, 1]>, dim_map=[0, 1]>
      %18, %19, %20 = get_tile_block_id : tile<i32>
      %21, %22 = load_view_tko weak %17[%18, %13] token=%0 : partition_view<tile=(1x1), padding_value = zero, tensor_view<32x8xi32, strides=[8, 1]>, dim_map=[0, 1]>, tile<i32> -> tile<1x1xi32>, token
      %23 = reshape %21 : tile<1x1xi32> -> tile<i32>
      %24 = assume div_by<16>, %arg2 : tile<ptr<f32>>
      %25 = make_tensor_view %24, shape = [32, 8], strides = [8, 1] : tensor_view<32x8xf32, strides=[8, 1]>
      %26 = make_partition_view %25 : partition_view<tile=(1x1), padding_value = zero, tensor_view<32x8xf32, strides=[8, 1]>, dim_map=[0, 1]>
      %27, %28 = load_view_tko weak %26[%18, %13] token=%0 : partition_view<tile=(1x1), padding_value = zero, tensor_view<32x8xf32, strides=[8, 1]>, dim_map=[0, 1]>, tile<i32> -> tile<1x1xf32>, token
      %29 = reshape %27 : tile<1x1xf32> -> tile<f32>
      %30, %31 = load_view_tko weak %5[%23, %7] token=%0 : partition_view<tile=(1x256), padding_value = zero, tensor_view<512x512xf32, strides=[512, 1]>, dim_map=[0, 1]>, tile<i32> -> tile<1x256xf32>, token
      %32 = reshape %29 : tile<f32> -> tile<1x1xf32>
      %33 = broadcast %32 : tile<1x1xf32> -> tile<1x256xf32>
      %34 = fma %30, %33, %14 rounding<nearest_even> : tile<1x256xf32>
      continue %34 : tile<1x256xf32>
    }
    %35 = assume div_by<16>, %arg3 : tile<ptr<f32>>
    %36 = make_tensor_view %35, shape = [32, 512], strides = [512, 1] : tensor_view<32x512xf32, strides=[512, 1]>
    %37 = make_partition_view %36 : partition_view<tile=(1x256), padding_value = zero, tensor_view<32x512xf32, strides=[512, 1]>, dim_map=[0, 1]>
    %38, %39, %40 = get_tile_block_id : tile<i32>
    %41, %42, %43 = get_tile_block_id : tile<i32>
    %44 = store_view_tko weak %12, %37[%38, %42] token=%0 : tile<1x256xf32>, partition_view<tile=(1x256), padding_value = zero, tensor_view<32x512xf32, strides=[512, 1]>, dim_map=[0, 1]>, tile<i32> -> token
    return
  }
}
